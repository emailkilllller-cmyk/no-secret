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
  GeneratedPhraseRepository({
    required SecretCryptoService crypto,
    NoSecretDatabase? database,
  })  : _crypto = crypto,
        _database = database ?? NoSecretDatabase.instance;

  final SecretCryptoService _crypto;
  final NoSecretDatabase _database;

  Future<GeneratedBatch> getOrCreateActiveBatch({required int wordCount}) async {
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

  Future<bool> addPhraseIfUnique({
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
    final encrypted = await _crypto.encryptText(phrase);
    return db.transaction((txn) async {
      final existing = await txn.query(
        'generated_phrase_fingerprints',
        columns: ['fingerprint'],
        where: 'fingerprint = ?',
        whereArgs: [fingerprint],
        limit: 1,
      );
      if (existing.isNotEmpty) return false;

      final now = DateTime.now().toUtc().toIso8601String();
      await txn.insert('generated_phrase_fingerprints', {
        'fingerprint': fingerprint,
        'first_seen_at': now,
      });
      await txn.insert('generated_phrase_records', {
        'id': '${batchId}_$fingerprint',
        'batch_id': batchId,
        'encrypted_phrase': encrypted,
        'fingerprint': fingerprint,
        'created_at': now,
      });
      return true;
    });
  }

  Future<int> phraseCount(int batchId) async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM generated_phrase_records WHERE batch_id = ?',
      [batchId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<void> completeBatch(int batchId) async {
    final count = await phraseCount(batchId);
    if (count != 100) {
      throw StateError('A batch can only complete after exactly 100 phrases.');
    }
    final db = await _database.database;
    await db.update(
      'generated_batches',
      {
        'status': 'completed',
        'completed_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: "id = ? AND status = 'in_progress'",
      whereArgs: [batchId],
    );
  }

  Future<GeneratedBatch?> getActiveBatch() async {
    final db = await _database.database;
    final rows = await db.query(
      'generated_batches',
      where: "status = 'in_progress'",
      orderBy: 'batch_number ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _batchFromRow(db, rows.single);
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
      columns: ['id', 'encrypted_phrase', 'created_at'],
      where: 'batch_id = ?',
      whereArgs: [batchId],
      orderBy: 'created_at ASC',
    );
  }

  Future<String> revealPhrase(String encryptedEnvelope) async {
    if (!await _crypto.hasEncryptionKey()) {
      throw StateError(
        'Encryption key is unavailable. No replacement key was generated.',
      );
    }
    return _crypto.decryptText(encryptedEnvelope);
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
