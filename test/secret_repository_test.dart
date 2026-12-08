import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/data/secret_repository.dart';
import 'package:no_secret/security/secret_crypto_service.dart';
import 'package:no_secret/security/secret_key_provider.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestKeyProvider implements SecretKeyProvider {
  final _random = Random(20261208);
  List<int>? _encryptionKey;
  List<int>? _fingerprintKey;

  List<int> _newKey() =>
      List<int>.generate(32, (_) => _random.nextInt(256), growable: false);

  @override
  Future<bool> hasEncryptionKey() async => _encryptionKey != null;

  @override
  Future<bool> hasFingerprintKey() async => _fingerprintKey != null;

  @override
  Future<List<int>> getOrCreateEncryptionKey() async =>
      _encryptionKey ??= _newKey();

  @override
  Future<List<int>> getOrCreateFingerprintKey() async =>
      _fingerprintKey ??= _newKey();
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory temporaryDirectory;
  late NoSecretDatabase database;
  late SecretRepository repository;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'no_secret_wallet_secret_test_',
    );
    database = NoSecretDatabase.forTesting(
      databasePath: p.join(temporaryDirectory.path, 'test.db'),
    );
    repository = SecretRepository(
      crypto: SecretCryptoService(_TestKeyProvider()),
      database: database,
    );
    final db = await database.database;
    for (final walletId in ['wallet-a', 'wallet-b']) {
      await db.insert('wallets', {
        'id': walletId,
        'name': walletId,
        'wallet_type': 'recovery_phrase',
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
  });

  tearDown(() async {
    await database.close();
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test('wallet secret is encrypted and bound to its wallet record', () async {
    const secret = 'wallet recovery secret fixture';
    await repository.saveEncryptedWalletSecret(
      recordId: 'secret-record-a',
      walletId: 'wallet-a',
      phrase: secret,
    );

    final db = await database.database;
    final stored = await db.query(
      'wallet_secret_records',
      columns: ['encrypted_payload'],
      where: 'id = ?',
      whereArgs: ['secret-record-a'],
      limit: 1,
    );
    expect(stored, hasLength(1));
    expect(stored.single['encrypted_payload'], isNot(contains(secret)));
    expect(await repository.readWalletSecret('secret-record-a'), secret);

    // If a stored row is rebound to another wallet, AES-GCM AAD validation
    // must reject it instead of returning the secret in the wrong context.
    await db.update(
      'wallet_secret_records',
      {'wallet_id': 'wallet-b'},
      where: 'id = ?',
      whereArgs: ['secret-record-a'],
    );
    await expectLater(
      repository.readWalletSecret('secret-record-a'),
      throwsA(anything),
    );
  });
}
