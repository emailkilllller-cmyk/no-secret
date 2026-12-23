import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'v6 migration canonicalises profile identity without deleting duplicate history',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ns_v6_profile_migration_',
      );
      final path = p.join(directory.path, 'legacy_v6.db');
      Database? legacy;
      NoSecretDatabase? upgraded;
      try {
        legacy = await databaseFactory.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 6,
            onCreate: (db, version) async {
              await db.execute('''
                CREATE TABLE phrase_balance_scan_results (
                  id TEXT PRIMARY KEY,
                  batch_id INTEGER NOT NULL,
                  phrase_record_id TEXT NOT NULL,
                  phrase_number INTEGER NOT NULL,
                  network_id TEXT NOT NULL,
                  asset_id TEXT NOT NULL,
                  derivation_profile TEXT NOT NULL,
                  network TEXT NOT NULL,
                  asset TEXT NOT NULL,
                  address_type TEXT NOT NULL,
                  derivation_path TEXT NOT NULL,
                  public_address TEXT NOT NULL,
                  token_contract_address TEXT,
                  result_status TEXT NOT NULL,
                  provider TEXT NOT NULL,
                  checked_at TEXT NOT NULL,
                  atomic_amount TEXT,
                  decimals INTEGER,
                  message TEXT
                )
              ''');
              await db.execute('''
                CREATE UNIQUE INDEX idx_phrase_balance_result_identity_v5
                ON phrase_balance_scan_results(
                  phrase_record_id, network_id, asset_id, derivation_profile,
                  derivation_path, public_address
                )
              ''');

              Future<void> addRow(
                String id,
                String profile,
                String status,
              ) async {
                await db.insert('phrase_balance_scan_results', {
                  'id': id,
                  'batch_id': 1,
                  'phrase_record_id': 'same-phrase',
                  'phrase_number': 1,
                  'network_id': 'eip155:1',
                  'asset_id': 'native:ETH',
                  'derivation_profile': profile,
                  'network': 'Ethereum',
                  'asset': 'ETH',
                  'address_type': 'EVM',
                  'derivation_path': "m/44'/60'/0'/0/0",
                  'public_address':
                      '0x1111111111111111111111111111111111111111',
                  'token_contract_address': null,
                  'result_status': status,
                  'provider': 'test-provider',
                  'checked_at': '2026-12-22T00:00:00.000Z',
                  'atomic_amount': status == 'complete' ? '0' : null,
                  'decimals': 18,
                  'message':
                      status == 'complete' ? null : 'historical failed row',
                });
              }

              await addRow('successful-old', "m/44'/60'/0'", 'complete');
              await addRow('failed-old', "m/44'/60'/0'/0", 'failed');
            },
          ),
        );
        await legacy.close();
        legacy = null;

        upgraded = NoSecretDatabase.forTesting(databasePath: path);
        final db = await upgraded.database;
        final rows = await db.query('phrase_balance_scan_results');
        expect(rows, hasLength(2));
        expect(
          rows.singleWhere((row) => row['id'] == 'successful-old')[
              'derivation_profile'],
          'BIP44-60',
        );
        expect(
          rows.singleWhere((row) => row['id'] == 'failed-old')[
              'derivation_profile'],
          'legacy-duplicate:failed-old',
        );
      } finally {
        await legacy?.close();
        await upgraded?.close();
        if (await directory.exists()) await directory.delete(recursive: true);
      }
    },
  );
}
