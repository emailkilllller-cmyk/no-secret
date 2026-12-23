import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/data/phrase_balance_scan_repository.dart';
import 'package:no_secret/security/native_balance_check_service.dart';
import 'package:no_secret/security/wallet_address_derivation_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('plan change rewinds cursor, preserves results, and saves idempotently', () async {
    final directory = await Directory.systemTemp.createTemp(
      'no_secret_scan_plan_',
    );
    final path = p.join(directory.path, 'scan_plan.db');
    final database = NoSecretDatabase.forTesting(databasePath: path);
    try {
      final db = await database.database;
      final now = DateTime.now().toUtc().toIso8601String();
      await db.insert('generated_batches', {
        'id': 1,
        'batch_number': 1,
        'word_count': 12,
        'status': 'in_progress',
        'created_at': now,
        'completed_at': null,
      });
      await db.insert('generated_phrase_records', {
        'id': 'phrase-1',
        'batch_id': 1,
        'encrypted_phrase': 'test-ciphertext-only',
        'fingerprint': 'test-fingerprint-1',
        'created_at': now,
        'deleted_at': null,
        'phrase_number': 1,
      });

      final repository = PhraseBalanceScanRepository(database: database);
      final phraseRows = <Map<String, Object?>>[
        <String, Object?>{'phrase_number': 1},
      ];
      await repository.prepare(1, phraseRows);

      final oldAddress = DerivedWalletAddress(
        network: 'Ethereum',
        asset: 'ETH',
        addressType: 'native',
        derivationPath: "m/44'/60'/0'/0/0",
        address: '0x1111111111111111111111111111111111111111',
        networkId: 'eip155:1',
        assetId: 'native:ETH',
        derivationProfile: 'BIP44-60',
      );
      final newAssetAddress = DerivedWalletAddress(
        network: 'Ethereum',
        asset: 'USDC',
        addressType: 'ERC-20',
        derivationPath: "m/44'/60'/0'/0/0",
        address: oldAddress.address,
        tokenContractAddress:
            '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48',
        networkId: 'eip155:1',
        assetId:
            'token:0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48',
        derivationProfile: 'BIP44-60',
      );

      NativeBalanceResult resultFor(DerivedWalletAddress address) =>
          NativeBalanceResult(
            network: address.network,
            asset: address.asset,
            address: address.address,
            status: BalanceCheckStatus.complete,
            provider: 'test-provider',
            checkedAt: DateTime.utc(2026, 12, 22),
            atomicAmount: BigInt.zero,
            decimals: address.asset == 'ETH' ? 18 : 6,
          );

      // A failed/unknown response for an identity in the current plan must
      // remain pending and retryable; it is never treated as a zero balance.
      final failedCurrentIdentity = <String, Object?>{
        'network_id': oldAddress.stableNetworkId,
        'asset_id': oldAddress.stableAssetId,
        'derivation_profile': oldAddress.stableDerivationProfile,
        'derivation_path': oldAddress.derivationPath,
        'public_address': oldAddress.address,
        'result_status': 'failed',
      };
      expect(
        repository.pendingAddresses(
          expectedAddresses: [oldAddress],
          savedResults: [failedCurrentIdentity],
        ),
        [oldAddress],
      );

      expect(
        repository.pendingAddresses(
          expectedAddresses: [oldAddress],
          savedResults: [
            <String, Object?>{
              ...failedCurrentIdentity,
              'result_status': 'accountNotFound',
            },
          ],
        ),
        isEmpty,
      );

      await repository.saveAddressResult(
        batchId: 1,
        phraseRecordId: 'phrase-1',
        phraseNumber: 1,
        address: oldAddress,
        result: NativeBalanceResult(
          network: oldAddress.network,
          asset: oldAddress.asset,
          address: oldAddress.address,
          status: BalanceCheckStatus.failed,
          provider: 'test-provider',
          checkedAt: DateTime.utc(2026, 12, 22),
          message: 'temporary provider failure',
        ),
      );
      await expectLater(
        repository.advancePhrase(
          batchId: 1,
          phraseNumber: 1,
          expectedAddresses: [oldAddress],
        ),
        throwsA(isA<StateError>()),
      );
      expect((await repository.getState(1))!.lastCompletedPhraseNumber, 0);

      await repository.saveAddressResult(
        batchId: 1,
        phraseRecordId: 'phrase-1',
        phraseNumber: 1,
        address: oldAddress,
        result: resultFor(oldAddress),
      );
      await repository.saveAddressResult(
        batchId: 1,
        phraseRecordId: 'phrase-1',
        phraseNumber: 1,
        address: oldAddress,
        result: resultFor(oldAddress),
      );
      await repository.advancePhrase(
        batchId: 1,
        phraseNumber: 1,
        expectedAddresses: [oldAddress],
      );
      expect((await repository.getState(1))!.lastCompletedPhraseNumber, 1);

      // Simulate a schema-v5 run that was completed before a new asset was
      // activated. Results remain; only the stale cursor is invalidated.
      await db.update(
        'phrase_balance_scan_runs',
        {'scan_plan_version': 'legacy-plan-before-new-asset'},
        where: 'batch_id = ?',
        whereArgs: [1],
      );
      // This failure belongs to a retired token from the previous address
      // plan. It remains stored, but cannot block completion of the new plan.
      await db.insert('phrase_balance_scan_results', {
        'id': 'phrase-1:retired-token-result',
        'batch_id': 1,
        'phrase_record_id': 'phrase-1',
        'phrase_number': 1,
        'network_id': 'eip155:1',
        'asset_id': 'token:retired-contract',
        'derivation_profile': 'BIP44-60',
        'network': 'Ethereum',
        'asset': 'RETIRED',
        'address_type': 'ERC-20',
        'derivation_path': oldAddress.derivationPath,
        'public_address': oldAddress.address,
        'token_contract_address': 'retired-contract',
        'result_status': 'failed',
        'provider': 'previous-provider',
        'checked_at': now,
        'atomic_amount': null,
        'decimals': 18,
        'message': 'retired asset result',
      });
      final reconciled = await repository.prepare(1, phraseRows);
      expect(reconciled.lastCompletedPhraseNumber, 0);
      expect(reconciled.completedPhrases, 0);
      expect(reconciled.status, 'paused');
      final retainedResults = await repository.listPhraseResults(
        batchId: 1,
        phraseRecordId: 'phrase-1',
      );
      expect(retainedResults, hasLength(2));
      expect(
        repository.pendingAddresses(
          expectedAddresses: [oldAddress, newAssetAddress],
          savedResults: retainedResults,
        ),
        [newAssetAddress],
      );

      // The already-confirmed ETH response is retained. The newly introduced
      // USDC identity can be saved without overwriting it, even on a retry.
      await repository.saveAddressResult(
        batchId: 1,
        phraseRecordId: 'phrase-1',
        phraseNumber: 1,
        address: newAssetAddress,
        result: resultFor(newAssetAddress),
      );
      await repository.saveAddressResult(
        batchId: 1,
        phraseRecordId: 'phrase-1',
        phraseNumber: 1,
        address: newAssetAddress,
        result: resultFor(newAssetAddress),
      );
      expect(await repository.listResults(1), hasLength(3));
      final allResults = await repository.listPhraseResults(
        batchId: 1,
        phraseRecordId: 'phrase-1',
      );
      expect(
        repository.pendingAddresses(
          expectedAddresses: [oldAddress, newAssetAddress],
          savedResults: allResults,
        ),
        isEmpty,
      );
      await repository.advancePhrase(
        batchId: 1,
        phraseNumber: 1,
        expectedAddresses: [oldAddress, newAssetAddress],
      );
      expect((await repository.getState(1))!.lastCompletedPhraseNumber, 1);

      final reopened = await repository.prepare(1, phraseRows);
      expect(reopened.lastCompletedPhraseNumber, 1);
      expect(await repository.listResults(1), hasLength(3));

      // The old failed row belongs to a retired asset and is retained for
      // audit, but cannot block completion of the fully checked current plan.
      await repository.complete(1);
      expect((await repository.getState(1))!.status, 'completed');
    } finally {
      await database.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });
}
