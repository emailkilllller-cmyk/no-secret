import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/generated_phrase_repository.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/data/phrase_balance_scan_repository.dart';
import 'package:no_secret/security/native_balance_check_service.dart';
import 'package:no_secret/security/secret_crypto_service.dart';
import 'package:no_secret/security/secret_key_provider.dart';
import 'package:no_secret/security/wallet_address_derivation_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemoryKeyProvider implements SecretKeyProvider {
  List<int>? _encryptionKey;
  List<int>? _fingerprintKey;

  List<int> _newKey(int salt) => List<int>.generate(
        32,
        (index) => (index * 7 + salt) % 256,
      );

  @override
  Future<bool> hasEncryptionKey() async => _encryptionKey != null;

  @override
  Future<bool> hasFingerprintKey() async => _fingerprintKey != null;

  @override
  Future<List<int>> getOrCreateEncryptionKey() async =>
      _encryptionKey ??= _newKey(19);

  @override
  Future<List<int>> getOrCreateFingerprintKey() async =>
      _fingerprintKey ??= _newKey(83);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory temporaryDirectory;
  late NoSecretDatabase database;
  late GeneratedPhraseRepository phraseRepository;
  late PhraseBalanceScanRepository scanRepository;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'no_secret_phrase_balance_scan_',
    );
    database = NoSecretDatabase.forTesting(
      databasePath: p.join(temporaryDirectory.path, 'test.db'),
    );
    phraseRepository = GeneratedPhraseRepository(
      crypto: SecretCryptoService(_MemoryKeyProvider()),
      database: database,
    );
    scanRepository = PhraseBalanceScanRepository(database: database);
    await database.database;
  });

  tearDown(() async {
    await database.close();
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  Future<(int, List<Map<String, Object?>>)> createFolderWithPhrases(
    int count,
  ) async {
    final batch = await phraseRepository.getOrCreateActiveBatch(wordCount: 12);
    for (var index = 0; index < count; index++) {
      await phraseRepository.addPhraseIfUnique(
        batchId: batch.id,
        phrase: 'private test phrase $index',
      );
    }
    return (batch.id, await phraseRepository.listEncryptedRecords(batch.id));
  }

  test('a folder scan is created paused and does not run automatically', () async {
    final (batchId, rows) = await createFolderWithPhrases(3);

    final state = await scanRepository.prepare(batchId, rows);

    expect(state.status, 'paused');
    expect(state.totalPhrases, 3);
    expect(state.completedPhrases, 0);
    expect(state.lastCompletedPhraseNumber, 0);
    expect(state.nextAllowedAt, isNull);
  });

  test('the next phrase start is persisted at least 15 seconds later', () async {
    expect(PhraseBalanceScanPolicy.maximumPhrasesPerMinute, 4);
    expect(PhraseBalanceScanPolicy.minimumInterval, const Duration(seconds: 15));
    final (batchId, rows) = await createFolderWithPhrases(2);
    await scanRepository.prepare(batchId, rows);
    final start = DateTime.utc(2026, 12, 10, 10);

    await scanRepository.markPhraseStarted(
      batchId: batchId,
      totalPhrases: rows.length,
      startedAt: start,
      minimumInterval: PhraseBalanceScanPolicy.minimumInterval,
    );

    final state = await scanRepository.getState(batchId);
    expect(state!.status, 'in_progress');
    expect(
      DateTime.parse(state.nextAllowedAt!),
      start.add(PhraseBalanceScanPolicy.minimumInterval),
    );
  });

  test('completed phrase results and cursor persist for folder-only resume', () async {
    final (batchId, rows) = await createFolderWithPhrases(2);
    await scanRepository.prepare(batchId, rows);
    final address = const DerivedWalletAddress(
      network: 'Ethereum',
      asset: 'ETH',
      addressType: 'EVM',
      derivationPath: "m/44'/60'/0'/0/0",
      address: '0x0000000000000000000000000000000000000001',
    );
    final result = NativeBalanceResult(
      network: 'Ethereum',
      asset: 'ETH',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      atomicAmount: BigInt.zero,
      decimals: 18,
    );

    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.first['id'] as String,
      phraseNumber: rows.first['phrase_number'] as int,
      address: address,
      result: result,
    );
    final partialResults = await scanRepository.listPhraseResults(
      batchId: batchId,
      phraseRecordId: rows.first['id'] as String,
    );
    expect(partialResults, hasLength(1));
    expect(
      (await scanRepository.getState(batchId))!.lastCompletedPhraseNumber,
      0,
    );

    await scanRepository.advancePhrase(
      batchId: batchId,
      phraseNumber: rows.first['phrase_number'] as int,
      expectedAddresses: [address],
    );

    final saved = await scanRepository.listResults(batchId);
    final state = await scanRepository.getState(batchId);
    expect(saved, hasLength(1));
    expect(saved.single['result_status'], 'complete');
    expect(saved.single['atomic_amount'], '0');
    expect(state!.lastCompletedPhraseNumber, 1);
    expect(state.completedPhrases, 1);

    final resumed = await scanRepository.prepare(batchId, rows);
    expect(resumed.status, 'paused');
    expect(resumed.completedPhrases, 1);
    expect(resumed.totalPhrases, 2);
  });

  test('reset removes prior results and restarts the cursor for one folder', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);
    const address = DerivedWalletAddress(
      network: 'Bitcoin',
      asset: 'BTC',
      addressType: 'Legacy',
      derivationPath: "m/44'/0'/0'/0/0",
      address: '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
    );
    final result = NativeBalanceResult(
      network: 'Bitcoin',
      asset: 'BTC',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      atomicAmount: BigInt.zero,
      decimals: 8,
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: rows.single['phrase_number'] as int,
      address: address,
      result: result,
    );
    await scanRepository.advancePhrase(
      batchId: batchId,
      phraseNumber: 1,
      expectedAddresses: [address],
    );

    await scanRepository.reset(batchId: batchId, totalPhrases: rows.length);

    expect(await scanRepository.listResults(batchId), isEmpty);
    final state = await scanRepository.getState(batchId);
    expect(state!.status, 'paused');
    expect(state.lastCompletedPhraseNumber, 0);
    expect(state.completedPhrases, 0);
  });

  test('a failed or missing address result cannot complete a phrase', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);
    const address = DerivedWalletAddress(
      network: 'Ethereum',
      asset: 'ETH',
      addressType: 'EVM',
      derivationPath: "m/44'/60'/0'/0/0",
      address: '0x0000000000000000000000000000000000000002',
    );

    await expectLater(
      scanRepository.advancePhrase(
        batchId: batchId,
        phraseNumber: 1,
        expectedAddresses: [address],
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      (await scanRepository.getState(batchId))!.lastCompletedPhraseNumber,
      0,
    );

    final failed = NativeBalanceResult(
      network: 'Ethereum',
      asset: 'ETH',
      address: address.address,
      status: BalanceCheckStatus.failed,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      message: 'temporary provider failure',
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: 1,
      address: address,
      result: failed,
    );

    await expectLater(
      scanRepository.advancePhrase(
        batchId: batchId,
        phraseNumber: 1,
        expectedAddresses: [address],
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      (await scanRepository.getState(batchId))!.lastCompletedPhraseNumber,
      0,
    );

    final complete = NativeBalanceResult(
      network: 'Ethereum',
      asset: 'ETH',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10, 1),
      atomicAmount: BigInt.zero,
      decimals: 18,
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: 1,
      address: address,
      result: complete,
    );

    await scanRepository.advancePhrase(
      batchId: batchId,
      phraseNumber: 1,
      expectedAddresses: [address],
    );
    expect(
      (await scanRepository.getState(batchId))!.lastCompletedPhraseNumber,
      1,
    );
  });

  test('accountNotFound is terminal but is not stored as confirmed zero', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);
    const address = DerivedWalletAddress(
      network: 'TRON',
      asset: 'TRX',
      addressType: 'Base58Check',
      derivationPath: "m/44'/195'/0'/0/0",
      address: 'TTestAddressForAccountNotFound12345',
    );
    final result = NativeBalanceResult(
      network: 'TRON',
      asset: 'TRX',
      address: address.address,
      status: BalanceCheckStatus.accountNotFound,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      message: 'Account not found; this is not a confirmed zero balance.',
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: 1,
      address: address,
      result: result,
    );

    await scanRepository.advancePhrase(
      batchId: batchId,
      phraseNumber: 1,
      expectedAddresses: [address],
    );

    final saved = await scanRepository.listPhraseResults(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
    );
    expect(saved.single['result_status'], 'accountNotFound');
    expect(saved.single['atomic_amount'], isNull);
    expect(
      (await scanRepository.getState(batchId))!.lastCompletedPhraseNumber,
      1,
    );
  });

  test('prepare rewinds a legacy cursor past phrases with failed results', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);
    const address = DerivedWalletAddress(
      network: 'Bitcoin',
      asset: 'BTC',
      addressType: 'Legacy',
      derivationPath: "m/44'/0'/0'/0/0",
      address: '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
    );
    final failed = NativeBalanceResult(
      network: 'Bitcoin',
      asset: 'BTC',
      address: address.address,
      status: BalanceCheckStatus.failed,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      message: 'temporary provider failure',
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: 1,
      address: address,
      result: failed,
    );

    // Simulate the cursor saved by the pre-fix Stage 8 implementation.
    final db = await database.database;
    await db.update(
      'phrase_balance_scan_runs',
      {'last_completed_phrase_number': 1, 'completed_phrases': 1},
      where: 'batch_id = ?',
      whereArgs: [batchId],
    );

    final repaired = await scanRepository.prepare(batchId, rows);
    expect(repaired.lastCompletedPhraseNumber, 0);
    expect(repaired.completedPhrases, 0);
    expect(repaired.status, 'paused');
  });


  test('a folder cannot be marked complete while phrase records remain', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);

    await expectLater(
      scanRepository.complete(batchId),
      throwsA(isA<StateError>()),
    );
    final state = await scanRepository.getState(batchId);
    expect(state!.status, 'paused');
  });

  test('deleting a phrase also deletes its saved balance results', () async {
    final (batchId, rows) = await createFolderWithPhrases(1);
    await scanRepository.prepare(batchId, rows);
    const address = DerivedWalletAddress(
      network: 'Bitcoin',
      asset: 'BTC',
      addressType: 'Legacy',
      derivationPath: "m/44'/0'/0'/0/0",
      address: '1BoatSLRHtKNngkdXEeobR76b53LETtpyT',
    );
    final result = NativeBalanceResult(
      network: 'Bitcoin',
      asset: 'BTC',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'test-provider',
      checkedAt: DateTime.utc(2026, 12, 10, 10),
      atomicAmount: BigInt.zero,
      decimals: 8,
    );
    await scanRepository.saveAddressResult(
      batchId: batchId,
      phraseRecordId: rows.single['id'] as String,
      phraseNumber: rows.single['phrase_number'] as int,
      address: address,
      result: result,
    );

    await phraseRepository.deletePhrase(rows.single['id'] as String);

    expect(await scanRepository.listResults(batchId), isEmpty);
  });
}
