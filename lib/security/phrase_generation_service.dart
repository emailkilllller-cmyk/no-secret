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

  Future<PhraseGenerationResult> generateOrResumeBatch({
    required int wordCount,
    required GenerationProgress onProgress,
    required bool Function() shouldPause,
  }) async {
    final batch = await _repository.getOrCreateActiveBatch(wordCount: wordCount);
    var completed = await _repository.phraseCount(batch.id);
    onProgress(completed, 100);

    while (completed < 100) {
      if (shouldPause()) {
        return PhraseGenerationResult(batch: batch, paused: true);
      }

      final phrase = bip39.generateMnemonic(
        strength: wordCount == 12 ? 128 : 256,
      );
      if (!bip39.validateMnemonic(phrase)) {
        throw StateError('BIP-39 generator returned an invalid mnemonic.');
      }

      final inserted = await _repository.addPhraseIfUnique(
        batchId: batch.id,
        phrase: phrase,
      );
      if (inserted) {
        completed++;
        onProgress(completed, 100);
      }
    }

    await _repository.completeBatch(batch.id);
    final batches = await _repository.listBatches();
    final completedBatch = batches.firstWhere((item) => item.id == batch.id);
    return PhraseGenerationResult(batch: completedBatch, paused: false);
  }
}
