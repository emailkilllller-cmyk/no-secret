import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:bip39/bip39.dart' as bip39;

import '../data/generated_phrase_repository.dart';

typedef GenerationProgress = void Function(int completed, int total);

class PhraseGenerationResult {
  const PhraseGenerationResult({
    required this.batch,
    required this.paused,
  });

  final GeneratedBatch batch;
  final bool paused;
}

/// Generates BIP-39 phrases locally. This service deliberately has no
/// address-derivation, RPC, or balance-checking integration.
class PhraseGenerationService {
  PhraseGenerationService(this._repository);

  final GeneratedPhraseRepository _repository;

  // One coordinator per UI isolate. Leaving the page requests a safe pause;
  // it does not leave an untracked generator running in the background.
  static bool _isRunning = false;
  static bool _pauseRequested = false;
  static final StreamController<bool> _stateController =
      StreamController<bool>.broadcast(sync: true);

  static bool get isRunning => _isRunning;
  static Stream<bool> get stateChanges => _stateController.stream;

  static void requestPause() {
    if (_isRunning) _pauseRequested = true;
  }

  Future<PhraseGenerationResult> generateOrResumeBatch({
    required int wordCount,
    required GenerationProgress onProgress,
    required bool Function() shouldPause,
  }) async {
    if (_isRunning) {
      throw StateError('Phrase generation is already running.');
    }

    _isRunning = true;
    _pauseRequested = false;
    _stateController.add(true);
    try {
      final batch = await _repository.getOrCreateActiveBatch(
        wordCount: wordCount,
      );
      var completed = await _repository.phraseCount(batch.id);
      onProgress(completed, 100);

      while (completed < 100) {
        if (_pauseRequested || shouldPause()) {
          await _repository.interruptBatch(batch.id);
          final pausedBatch = GeneratedBatch(
            id: batch.id,
            batchNumber: batch.batchNumber,
            wordCount: batch.wordCount,
            status: 'interrupted',
            createdAt: batch.createdAt,
            completedCount: completed,
          );
          return PhraseGenerationResult(batch: pausedBatch, paused: true);
        }

        final phrase = bip39.generateMnemonic(
          strength: wordCount == 12 ? 128 : 256,
          randomBytes: _secureRandomBytes,
        );
        if (!bip39.validateMnemonic(phrase)) {
          throw StateError('BIP-39 generator returned an invalid mnemonic.');
        }

        final result = await _repository.addPhraseIfUnique(
          batchId: batch.id,
          phrase: phrase,
        );
        switch (result) {
          case PhraseInsertResult.inserted:
            completed++;
            onProgress(completed, 100);
            break;
          case PhraseInsertResult.duplicate:
            // Try again with fresh secure randomness.
            break;
          case PhraseInsertResult.batchFull:
            // Re-read the committed row count when another writer filled the
            // final slot while this invocation was encrypting its candidate.
            completed = await _repository.phraseCount(batch.id);
            onProgress(completed, 100);
            if (completed < 100) {
              throw StateError(
                'Batch reported full before reaching 100 phrases.',
              );
            }
            break;
        }
      }

      await _repository.completeBatch(batch.id);
      final batches = await _repository.listBatches();
      final completedBatch = batches.firstWhere((item) => item.id == batch.id);
      return PhraseGenerationResult(batch: completedBatch, paused: false);
    } finally {
      _isRunning = false;
      _pauseRequested = false;
      _stateController.add(false);
    }
  }

  /// Always supplies full-range entropy from Dart's platform CSPRNG instead
  /// of relying on a package's default random-byte provider.
  static Uint8List _secureRandomBytes(int length) {
    if (length <= 0) {
      throw ArgumentError.value(
        length,
        'length',
        'Entropy length must be positive.',
      );
    }
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256), growable: false),
    );
  }
}
