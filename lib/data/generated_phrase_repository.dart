import 'package:sqflite/sqflite.dart';

import '../security/secret_crypto_service.dart';
import 'no_secret_database.dart';

class GeneratedBatch {
  const GeneratedBatch({
    required this.id,
    required this.batchNumber,
    required this.wordCount,
    required this.status,
    required this.createdAt,
    required this.completedCount,
  });

  final int id;
  final int batchNumber;
  final int wordCount;
  final String status;
  final String createdAt;
  final int completedCount;
}

enum PhraseInsertResult { inserted, duplicate, batchFull }

class GeneratedPhraseRecord {
  const GeneratedPhraseRecord({
    required this.id,
    required this.batchId,
    required this.encryptedPhrase,
    required this.fingerprint,
    required this.createdAt,
  });

  final String id;
  final int batchId;
  final String encryptedPhrase;
  final String fingerprint;
  final String createdAt;
}

/// Stores generated phrases only as AES-GCM envelopes. Fingerprints are
/// persistent tombstones and remain after a phrase is deleted from the UI.
class GeneratedPhraseRepository {
  factory GeneratedPhraseRepository({
    required SecretCryptoService crypto,
    NoSecretDatabase? database,
  }) =>
      GeneratedPhraseRepository._(
        crypto: crypto,
        database: database ?? NoSecretDatabase.instance,
      );

  GeneratedPhraseRepository._({
    required this._crypto,
    required this._database,
  });

  final SecretCryptoService _crypto;
  final NoSecretDatabase _database;

  Future<GeneratedBatch> getOrCreateActiveBatch({
    required int wordCount,
  }) async {
    if (wordCount != 12 && wordCount != 24) {
      throw ArgumentError.value(wordCount, 'wordCount');
    }
    final db = await _database.database;
    return db.transaction((txn) async {
      final active = await txn.query(
        'generated_batches',
        where: "status = 'in_progress'",
        orderBy: 'batch_number ASC',
        limit: 1,
      );
      if (active.isNotEmpty) {
        final row = active.single;
        if (row['word_count'] != wordCount) {
          throw StateError(
            'An unfinished batch exists with ${row['word_count']} words. Resume it first.',
          );
        }
        return _batchFromRow(txn, row);
      }

      // Resume interrupted legacy batches before creating a new batch.
      final interrupted = await txn.query(
        'generated_batches',
        where: "status = 'interrupted'",
        orderBy: 'batch_number ASC',
        limit: 1,
      );
      if (interrupted.isNotEmpty) {
        final row = interrupted.single;
        if (row['word_count'] != wordCount) {
          throw StateError(
            'An interrupted batch exists with ${row['word_count']} words. Resume it first.',
          );
        }
        final updated = await txn.update(
          'generated_batches',
          {'status': 'in_progress'},
          where: "id = ? AND status = 'interrupted'",
          whereArgs: [row['id']],
        );
        if (updated != 1) {
          throw StateError('The interrupted batch could not be resumed safely.');
        }
        return _batchFromRow(txn, {...row, 'status': 'in_progress'});
      }

      final maxRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(batch_number), 0) AS last_number FROM generated_batches',
      );
      final nextNumber = (maxRows.first['last_number'] as int) + 1;
      final now = DateTime.now().toUtc().toIso8601String();
      final id = await txn.insert('generated_batches', {
        'batch_number': nextNumber,
        'word_count': wordCount,
        'status': 'in_progress',
        'created_at': now,
      });
      return GeneratedBatch(
        id: id,
        batchNumber: nextNumber,
        wordCount: wordCount,
        status: 'in_progress',
        createdAt: now,
        completedCount: 0,
      );
    });
  }

  Future<PhraseInsertResult> addPhraseIfUnique({
    required int batchId,
    required String phrase,
  }) async {
    final db = await _database.database;
    final tombstoneRows = await db.rawQuery('''
      SELECT
        (SELECT COUNT(*) FROM generated_phrase_fingerprints) +
        (SELECT COUNT(*) FROM generated_phrase_records) AS count
    ''');
    final tombstoneCount = Sqflite.firstIntValue(tombstoneRows) ?? 0;
    if (tombstoneCount > 0 && !await _crypto.hasFingerprintKey()) {
      throw StateError(
        'Fingerprint key is missing while duplicate history exists. '
        'Generation is blocked to protect the global uniqueness guarantee.',
      );
    }
    final recordRows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM generated_phrase_records',
    );
    final walletRows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM wallet_secret_records',
    );
    final encryptedRecordCount =
        (Sqflite.firstIntValue(recordRows) ?? 0) +
        (Sqflite.firstIntValue(walletRows) ?? 0);
    if (encryptedRecordCount > 0 && !await _crypto.hasEncryptionKey()) {
      throw StateError(
        'Encryption key is missing while encrypted wallet or phrase data exists. '
        'Generation is blocked to avoid replacing the original key.',
      );
    }

    final fingerprint = await _crypto.fingerprintPhrase(phrase);
    final recordId = '${batchId}_$fingerprint';
    final encrypted = await _crypto.encryptText(
      phrase,
      associatedData: _phraseAssociatedData(recordId, batchId),
    );

    return db.transaction((txn) async {
      final batches = await txn.query(
        'generated_batches',
        columns: ['status'],
        where: 'id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      if (batches.isEmpty || batches.single['status'] != 'in_progress') {
        throw StateError('Phrases can only be added to an active batch.');
      }

      final countRows = await txn.rawQuery(
        'SELECT COUNT(*) AS count FROM generated_phrase_records WHERE batch_id = ?',
        [batchId],
      );
      if ((Sqflite.firstIntValue(countRows) ?? 0) >= 100) {
        return PhraseInsertResult.batchFull;
      }

      final existing = await txn.rawQuery('''
        SELECT fingerprint FROM generated_phrase_fingerprints
        WHERE fingerprint = ?
        UNION ALL
        SELECT fingerprint FROM generated_phrase_records
        WHERE fingerprint = ?
        LIMIT 1
      ''', [fingerprint, fingerprint]);
      if (existing.isNotEmpty) return PhraseInsertResult.duplicate;

      final positionRows = await txn.rawQuery('''
        SELECT COALESCE(MAX(position), 0) AS last_position
        FROM (
          SELECT phrase_number AS position
          FROM generated_phrase_records WHERE batch_id = ?
          UNION ALL
          SELECT phrase_number AS position
          FROM generated_phrase_fingerprints WHERE batch_id = ?
        )
      ''', [batchId, batchId]);
      final phraseNumber = (Sqflite.firstIntValue(positionRows) ?? 0) + 1;
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.insert('generated_phrase_fingerprints', {
        'fingerprint': fingerprint,
        'first_seen_at': now,
        'batch_id': batchId,
        'phrase_number': phraseNumber,
      });
      await txn.insert('generated_phrase_records', {
        'id': recordId,
        'batch_id': batchId,
        'encrypted_phrase': encrypted,
        'fingerprint': fingerprint,
        'created_at': now,
        'phrase_number': phraseNumber,
      });
      return PhraseInsertResult.inserted;
    });
  }

  String _phraseAssociatedData(String recordId, int batchId) =>
      'generated_phrase_records|${recordId.length}:$recordId|$batchId';

  Future<int> phraseCount(int batchId) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM generated_phrase_records WHERE batch_id = ?',
      [batchId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<void> completeBatch(int batchId) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final batches = await txn.query(
        'generated_batches',
        columns: ['status'],
        where: 'id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      if (batches.isEmpty) throw StateError('Batch does not exist.');

      final status = batches.single['status'] as String;
      // Completion is historical: deleting a phrase later must not make a
      // completed batch invalid or cause an idempotent completion to fail.
      if (status == 'completed') return;
      if (status != 'in_progress') {
        throw StateError('Only an active batch can be completed.');
      }

      final countRows = await txn.rawQuery(
        'SELECT COUNT(*) AS count FROM generated_phrase_records WHERE batch_id = ?',
        [batchId],
      );
      final count = Sqflite.firstIntValue(countRows) ?? 0;
      if (count != 100) {
        throw StateError('A batch can only complete after exactly 100 phrases.');
      }

      final updated = await txn.update(
        'generated_batches',
        {
          'status': 'completed',
          'completed_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: "id = ? AND status = 'in_progress'",
        whereArgs: [batchId],
      );
      if (updated != 1) {
        throw StateError('Batch completion lost its active status.');
      }
    });
  }

  Future<void> interruptBatch(int batchId) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'generated_batches',
        columns: ['status'],
        where: 'id = ?',
        whereArgs: [batchId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Batch does not exist.');
      final status = rows.single['status'] as String;
      if (status == 'interrupted') return;
      if (status != 'in_progress') {
        throw StateError('Only an active batch can be interrupted.');
      }
      final updated = await txn.update(
        'generated_batches',
        {'status': 'interrupted'},
        where: "id = ? AND status = 'in_progress'",
        whereArgs: [batchId],
      );
      if (updated != 1) {
        throw StateError('Batch interruption lost its active status.');
      }
    });
  }

  Future<GeneratedBatch?> getActiveBatch() async {
    final db = await _database.database;
    final activeRows = await db.query(
      'generated_batches',
      where: "status = 'in_progress'",
      orderBy: 'batch_number ASC',
      limit: 1,
    );
    if (activeRows.isNotEmpty) {
      return _batchFromRow(db, activeRows.single);
    }

    // An interrupted batch can exist after an app/process interruption or a
    // schema migration. Surface the oldest one so the UI can offer resume
    // instead of hiding its progress behind a newer completed batch.
    final interruptedRows = await db.query(
      'generated_batches',
      where: "status = 'interrupted'",
      orderBy: 'batch_number ASC',
      limit: 1,
    );
    if (interruptedRows.isEmpty) return null;
    return _batchFromRow(db, interruptedRows.single);
  }

  Future<List<GeneratedBatch>> listBatches() async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT b.*, COUNT(r.id) AS phrase_count
      FROM generated_batches b
      LEFT JOIN generated_phrase_records r ON r.batch_id = b.id
      GROUP BY b.id
      ORDER BY b.batch_number DESC
    ''');
    return rows.map((row) => GeneratedBatch(
      id: row['id'] as int,
      batchNumber: row['batch_number'] as int,
      wordCount: row['word_count'] as int,
      status: row['status'] as String,
      createdAt: row['created_at'] as String,
      completedCount: row['phrase_count'] as int,
    )).toList();
  }

  Future<List<Map<String, Object?>>> listEncryptedRecords(int batchId) async {
    final db = await _database.database;
    return db.query(
      'generated_phrase_records',
      columns: ['id', 'batch_id', 'encrypted_phrase', 'created_at', 'phrase_number'],
      where: 'batch_id = ?',
      whereArgs: [batchId],
      orderBy: 'phrase_number ASC, created_at ASC',
    );
  }

  Future<String> revealPhrase({
    required String recordId,
    required int batchId,
    required String encryptedEnvelope,
  }) async {
    if (!await _crypto.hasEncryptionKey()) {
      throw StateError(
        'Encryption key is unavailable. No replacement key was generated.',
      );
    }
    return _crypto.decryptText(
      encryptedEnvelope,
      associatedData: _phraseAssociatedData(recordId, batchId),
    );
  }

  Future<void> deletePhrase(String recordId) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'generated_phrase_records',
        columns: ['fingerprint'],
        where: 'id = ?',
        whereArgs: [recordId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final fingerprint = rows.single['fingerprint'] as String;
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.delete(
        'generated_phrase_records',
        where: 'id = ?',
        whereArgs: [recordId],
      );
      await txn.delete(
        'phrase_balance_scan_results',
        where: 'phrase_record_id = ?',
        whereArgs: [recordId],
      );
      final tombstoneUpdated = await txn.update(
        'generated_phrase_fingerprints',
        {'deleted_at': now},
        where: 'fingerprint = ?',
        whereArgs: [fingerprint],
      );
      if (tombstoneUpdated != 1) {
        throw StateError(
          'Phrase fingerprint history is inconsistent. Deletion was rolled back.',
        );
      }
    });
  }

  Future<GeneratedBatch> _batchFromRow(
    DatabaseExecutor txn,
    Map<String, Object?> row,
  ) async {
    final countRows = await txn.rawQuery(
      'SELECT COUNT(*) AS count FROM generated_phrase_records WHERE batch_id = ?',
      [row['id']],
    );
    return GeneratedBatch(
      id: row['id'] as int,
      batchNumber: row['batch_number'] as int,
      wordCount: row['word_count'] as int,
      status: row['status'] as String,
      createdAt: row['created_at'] as String,
      completedCount: Sqflite.firstIntValue(countRows) ?? 0,
    );
  }
}
