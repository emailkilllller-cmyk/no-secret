import 'package:sqflite/sqflite.dart';

import '../security/native_balance_check_service.dart';
import '../security/wallet_address_derivation_service.dart';
import 'no_secret_database.dart';

class PhraseBalanceScanPolicy {
  static const int maximumPhrasesPerMinute = 4;
  static const Duration minimumInterval = Duration(seconds: 15);
}

class PhraseBalanceScanState {
  const PhraseBalanceScanState({
    required this.batchId,
    required this.status,
    required this.lastCompletedPhraseNumber,
    required this.completedPhrases,
    required this.totalPhrases,
    required this.updatedAt,
    this.nextAllowedAt,
    this.startedAt,
    this.finishedAt,
  });

  final int batchId;
  final String status;
  final int lastCompletedPhraseNumber;
  final int completedPhrases;
  final int totalPhrases;
  final String updatedAt;
  final String? nextAllowedAt;
  final String? startedAt;
  final String? finishedAt;

  factory PhraseBalanceScanState.fromRow(Map<String, Object?> row) =>
      PhraseBalanceScanState(
        batchId: row['batch_id'] as int,
        status: row['status'] as String,
        lastCompletedPhraseNumber:
            row['last_completed_phrase_number'] as int,
        completedPhrases: row['completed_phrases'] as int,
        totalPhrases: row['total_phrases'] as int,
        updatedAt: row['updated_at'] as String,
        nextAllowedAt: row['next_allowed_at'] as String?,
        startedAt: row['started_at'] as String?,
        finishedAt: row['finished_at'] as String?,
      );
}

/// Persists only public addresses and balance responses. Mnemonics, seeds and
/// private keys are never accepted by or stored in this repository.
class PhraseBalanceScanRepository {
  PhraseBalanceScanRepository({NoSecretDatabase? database})
      : _database = database ?? NoSecretDatabase.instance;

  final NoSecretDatabase _database;

  Future<PhraseBalanceScanState?> getState(int batchId) async {
    final db = await _database.database;
    final rows = await db.query(
      'phrase_balance_scan_runs',
      where: 'batch_id = ?',
      whereArgs: [batchId],
      limit: 1,
    );
    return rows.isEmpty ? null : PhraseBalanceScanState.fromRow(rows.single);
  }

  /// Reconciles the saved cursor against the folder's current phrase list.
  /// Nothing starts automatically: an explicit user action is still required.
  Future<PhraseBalanceScanState> prepare(
    int batchId,
    List<Map<String, Object?>> phraseRows,
  ) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      final existingRows = await txn.query(
        'phrase_balance_scan_runs',
        where: 'batch_id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      final existing = existingRows.isEmpty ? null : existingRows.single;
      var lastCompleted =
          existing?['last_completed_phrase_number'] as int? ?? 0;

      // Stage 8 originally advanced the phrase cursor even when one or more
      // providers returned `failed`. Repair such saved runs before calculating
      // progress so those phrases are retried instead of silently skipped.
      if (lastCompleted > 0) {
        final failedRows = await txn.query(
          'phrase_balance_scan_results',
          columns: ['phrase_number'],
          where: "batch_id = ? AND phrase_number <= ? "
              "AND result_status NOT IN ('complete', 'accountNotFound')",
          whereArgs: [batchId, lastCompleted],
          orderBy: 'phrase_number ASC',
          limit: 1,
        );
        if (failedRows.isNotEmpty) {
          final firstFailedNumber = failedRows.first['phrase_number'] as int;
          final precedingNumbers = phraseRows
              .map((row) => row['phrase_number'] as int? ?? 0)
              .where((number) => number < firstFailedNumber)
              .toList();
          lastCompleted = precedingNumbers.isEmpty
              ? 0
              : precedingNumbers.reduce((a, b) => a > b ? a : b);
        }
      }

      final completedCount = phraseRows.where((row) {
        final number = row['phrase_number'] as int? ?? 0;
        return number <= lastCompleted;
      }).length;
      final hasPending = phraseRows.any((row) {
        final number = row['phrase_number'] as int? ?? 0;
        return number > lastCompleted;
      });
      final status = phraseRows.isNotEmpty && !hasPending
          ? 'completed'
          : 'paused';
      final now = DateTime.now().toUtc().toIso8601String();
      final values = <String, Object?>{
        'status': status,
        'last_completed_phrase_number': lastCompleted,
        'completed_phrases': completedCount,
        'total_phrases': phraseRows.length,
        'updated_at': now,
        'finished_at': status == 'completed'
            ? (existing?['finished_at'] as String?) ?? now
            : null,
      };

      if (existing == null) {
        await txn.insert('phrase_balance_scan_runs', {
          'batch_id': batchId,
          'status': status,
          'last_completed_phrase_number': 0,
          'completed_phrases': completedCount,
          'total_phrases': phraseRows.length,
          'next_allowed_at': null,
          'started_at': null,
          'updated_at': now,
          'finished_at': status == 'completed' ? now : null,
        });
      } else {
        await txn.update(
          'phrase_balance_scan_runs',
          values,
          where: 'batch_id = ?',
          whereArgs: [batchId],
        );
      }

      final result = await txn.query(
        'phrase_balance_scan_runs',
        where: 'batch_id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      return PhraseBalanceScanState.fromRow(result.single);
    });
  }

  /// Saves the next allowed start before decrypting or querying a phrase.
  /// If Android closes the process mid-check, resuming still observes the
  /// minimum 15-second start-to-start interval and retries that phrase.
  Future<void> markPhraseStarted({
    required int batchId,
    required int totalPhrases,
    required DateTime startedAt,
    required Duration minimumInterval,
  }) async {
    final db = await _database.database;
    final nextAllowed = startedAt.add(minimumInterval).toUtc();
    await db.update(
      'phrase_balance_scan_runs',
      {
        'status': 'in_progress',
        'total_phrases': totalPhrases,
        'started_at': startedAt.toUtc().toIso8601String(),
        'next_allowed_at': nextAllowed.toIso8601String(),
        'updated_at': startedAt.toUtc().toIso8601String(),
        'finished_at': null,
      },
      where: 'batch_id = ?',
      whereArgs: [batchId],
    );
  }

  Future<void> saveAddressResult({
    required int batchId,
    required String phraseRecordId,
    required int phraseNumber,
    required DerivedWalletAddress address,
    required NativeBalanceResult result,
  }) async {
    final db = await _database.database;
    await db.insert(
      'phrase_balance_scan_results',
      {
        'id': '$phraseRecordId:${address.network}:${address.asset}:${address.address}',
        'batch_id': batchId,
        'phrase_record_id': phraseRecordId,
        'phrase_number': phraseNumber,
        'network': address.network,
        'asset': address.asset,
        'address_type': address.addressType,
        'derivation_path': address.derivationPath,
        'public_address': address.address,
        'token_contract_address': address.tokenContractAddress,
        'result_status': result.status.name,
        'provider': result.provider,
        'checked_at': result.checkedAt.toUtc().toIso8601String(),
        'atomic_amount': result.atomicAmount?.toString(),
        'decimals': result.decimals,
        'message': result.message,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, Object?>>> listPhraseResults({
    required int batchId,
    required String phraseRecordId,
  }) async {
    final db = await _database.database;
    return db.query(
      'phrase_balance_scan_results',
      where: 'batch_id = ? AND phrase_record_id = ?',
      whereArgs: [batchId, phraseRecordId],
      orderBy: 'network ASC, asset ASC',
    );
  }

  Future<void> advancePhrase({
    required int batchId,
    required int phraseNumber,
    required List<DerivedWalletAddress> expectedAddresses,
  }) async {
    if (expectedAddresses.isEmpty) {
      throw ArgumentError.value(
        expectedAddresses,
        'expectedAddresses',
        'At least one derived address is required before completing a phrase.',
      );
    }

    final db = await _database.database;
    await db.transaction((txn) async {
      final runRows = await txn.query(
        'phrase_balance_scan_runs',
        columns: ['last_completed_phrase_number'],
        where: 'batch_id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      if (runRows.isEmpty) {
        throw StateError('No scan run exists for folder $batchId.');
      }
      final currentCursor =
          runRows.single['last_completed_phrase_number'] as int;
      if (phraseNumber <= currentCursor) {
        throw StateError(
          'Phrase $phraseNumber is already behind the scan cursor.',
        );
      }
      final earlierPendingRows = await txn.query(
        'generated_phrase_records',
        columns: ['phrase_number'],
        where: 'batch_id = ? AND phrase_number > ? AND phrase_number < ?',
        whereArgs: [batchId, currentCursor, phraseNumber],
        limit: 1,
      );
      if (earlierPendingRows.isNotEmpty) {
        throw StateError(
          'An earlier phrase must be completed before phrase $phraseNumber.',
        );
      }

      final phraseRows = await txn.query(
        'generated_phrase_records',
        columns: ['id'],
        where: 'batch_id = ? AND phrase_number = ?',
        whereArgs: [batchId, phraseNumber],
        limit: 1,
      );
      if (phraseRows.isEmpty) {
        throw StateError('Phrase record $phraseNumber no longer exists.');
      }
      final phraseRecordId = phraseRows.single['id'] as String;
      final savedRows = await txn.query(
        'phrase_balance_scan_results',
        where: 'batch_id = ? AND phrase_record_id = ?',
        whereArgs: [batchId, phraseRecordId],
      );
      final savedByKey = <String, Map<String, Object?>>{
        for (final row in savedRows)
          _addressResultKey(
            row['network'] as String,
            row['asset'] as String,
            row['public_address'] as String,
          ): row,
      };

      final missing = <String>[];
      final unsuccessful = <String>[];
      for (final address in expectedAddresses) {
        final key = _addressResultKey(
          address.network,
          address.asset,
          address.address,
        );
        final saved = savedByKey[key];
        if (saved == null) {
          missing.add(key);
          continue;
        }
        final status = saved['result_status'];
        // `accountNotFound` is a completed provider response, but is not
        // presented as a confirmed zero balance. `failed` and unknown statuses
        // remain retryable and must never advance the phrase cursor.
        if (status != 'complete' && status != 'accountNotFound') {
          unsuccessful.add(key);
        }
      }

      if (missing.isNotEmpty || unsuccessful.isNotEmpty) {
        throw StateError(
          'Phrase $phraseNumber is not complete: '
          '${missing.length} missing address result(s), '
          '${unsuccessful.length} unsuccessful address result(s).',
        );
      }

      final countRows = await txn.rawQuery(
        'SELECT COUNT(*) AS count FROM generated_phrase_records '
        'WHERE batch_id = ? AND phrase_number <= ?',
        [batchId, phraseNumber],
      );
      final completedCount = Sqflite.firstIntValue(countRows) ?? 0;
      await txn.update(
        'phrase_balance_scan_runs',
        {
          'last_completed_phrase_number': phraseNumber,
          'completed_phrases': completedCount,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'batch_id = ?',
        whereArgs: [batchId],
      );
    });
  }

  String _addressResultKey(String network, String asset, String address) =>
      '$network|$asset|$address';

  Future<void> reset({required int batchId, required int totalPhrases}) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      await txn.delete(
        'phrase_balance_scan_results',
        where: 'batch_id = ?',
        whereArgs: [batchId],
      );
      await txn.update(
        'phrase_balance_scan_runs',
        {
          'status': 'paused',
          'last_completed_phrase_number': 0,
          'completed_phrases': 0,
          'total_phrases': totalPhrases,
          'next_allowed_at': null,
          'started_at': null,
          'updated_at': now,
          'finished_at': null,
        },
        where: 'batch_id = ?',
        whereArgs: [batchId],
      );
    });
  }

  Future<void> pause(int batchId) async {
    final db = await _database.database;
    await db.update(
      'phrase_balance_scan_runs',
      {
        'status': 'paused',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'batch_id = ?',
      whereArgs: [batchId],
    );
  }

  Future<void> complete(int batchId) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final runRows = await txn.query(
        'phrase_balance_scan_runs',
        columns: ['last_completed_phrase_number'],
        where: 'batch_id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      if (runRows.isEmpty) {
        throw StateError('No scan run exists for folder $batchId.');
      }
      final cursor = runRows.single['last_completed_phrase_number'] as int;
      final pendingRows = await txn.query(
        'generated_phrase_records',
        columns: ['phrase_number'],
        where: 'batch_id = ? AND phrase_number > ?',
        whereArgs: [batchId, cursor],
        limit: 1,
      );
      if (pendingRows.isNotEmpty) {
        throw StateError(
          'Folder $batchId still has uncompleted phrase records.',
        );
      }
      final unsuccessfulRows = await txn.query(
        'phrase_balance_scan_results',
        columns: ['phrase_number'],
        where: "batch_id = ? AND phrase_number <= ? "
            "AND result_status NOT IN ('complete', 'accountNotFound')",
        whereArgs: [batchId, cursor],
        orderBy: 'phrase_number ASC',
        limit: 1,
      );
      if (unsuccessfulRows.isNotEmpty) {
        throw StateError(
          'Folder $batchId contains an unsuccessful address lookup.',
        );
      }
      await txn.update(
        'phrase_balance_scan_runs',
        {
          'status': 'completed',
          'finished_at': now,
          'updated_at': now,
        },
        where: 'batch_id = ?',
        whereArgs: [batchId],
      );
    });
  }

  Future<List<Map<String, Object?>>> listResults(int batchId) async {
    final db = await _database.database;
    return db.query(
      'phrase_balance_scan_results',
      where: 'batch_id = ?',
      whereArgs: [batchId],
      orderBy: 'phrase_number ASC, network ASC, asset ASC',
    );
  }
}
