import 'package:sqflite/sqflite.dart';

import '../security/secret_crypto_service.dart';
import 'no_secret_database.dart';

/// Persists wallet recovery phrases only in encrypted form.
/// Temporary-processing wallets must not call this repository.
class SecretRepository {
  factory SecretRepository({
    required SecretCryptoService crypto,
    NoSecretDatabase? database,
  }) =>
      SecretRepository._(
        crypto: crypto,
        database: database ?? NoSecretDatabase.instance,
      );

  SecretRepository._({
    required this._crypto,
    required this._database,
  });

  final SecretCryptoService _crypto;
  final NoSecretDatabase _database;

  Future<void> saveEncryptedWalletSecret({
    required String recordId,
    required String walletId,
    required String phrase,
  }) async {
    if (phrase.trim().isEmpty) {
      throw ArgumentError.value(phrase, 'phrase', 'Phrase cannot be empty.');
    }
    final db = await _database.database;
    final phraseRows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM generated_phrase_records',
    );
    final walletRows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM wallet_secret_records',
    );
    final encryptedRecordCount =
        (Sqflite.firstIntValue(phraseRows) ?? 0) +
        (Sqflite.firstIntValue(walletRows) ?? 0);
    if (encryptedRecordCount > 0 && !await _crypto.hasEncryptionKey()) {
      throw StateError(
        'Encryption key is missing while encrypted records exist. '
        'Refusing to create a replacement key.',
      );
    }
    final fingerprintRows = await db.rawQuery('''
      SELECT
        (SELECT COUNT(*) FROM generated_phrase_fingerprints) +
        (SELECT COUNT(*) FROM generated_phrase_records) AS count
    ''');
    final fingerprintCount = Sqflite.firstIntValue(fingerprintRows) ?? 0;
    if (fingerprintCount > 0 && !await _crypto.hasFingerprintKey()) {
      throw StateError(
        'Fingerprint key is missing while duplicate history exists. '
        'Refusing to create a replacement key.',
      );
    }
    final encrypted = await _crypto.encryptText(
      phrase,
      associatedData: _walletSecretAssociatedData(recordId, walletId),
    );
    await db.insert(
      'wallet_secret_records',
      {
        'id': recordId,
        'wallet_id': walletId,
        'encrypted_payload': encrypted,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.abort,
    );
  }

  Future<String?> readWalletSecret(String recordId) async {
    final db = await _database.database;
    final rows = await db.query(
      'wallet_secret_records',
      columns: ['encrypted_payload', 'wallet_id'],
      where: 'id = ?',
      whereArgs: [recordId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return _crypto.decryptText(
      row['encrypted_payload'] as String,
      associatedData: _walletSecretAssociatedData(
        recordId,
        row['wallet_id'] as String,
      ),
    );
  }

  String _walletSecretAssociatedData(String recordId, String walletId) =>
      'wallet_secret_records|${recordId.length}:$recordId|'
      '${walletId.length}:$walletId';

  Future<void> deleteWalletSecret(String recordId) async {
    final db = await _database.database;
    await db.delete(
      'wallet_secret_records',
      where: 'id = ?',
      whereArgs: [recordId],
    );
  }
}
