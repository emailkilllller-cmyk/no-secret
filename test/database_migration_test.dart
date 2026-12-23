import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/data/phrase_balance_scan_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('v4 scan data migrates to v7 and old cursor rewinds without deleting results', () async {
    final directory = await Directory.systemTemp.createTemp(
      'no_secret_schema_migration_',
    );
    final path = p.join(directory.path, 'legacy_v4.db');
    Database? legacy;
    NoSecretDatabase? upgraded;
    try {
      legacy = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE phrase_balance_scan_results (
                id TEXT PRIMARY KEY,
                batch_id INTEGER NOT NULL,
                phrase_record_id TEXT NOT NULL,
                phrase_number INTEGER NOT NULL,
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
              CREATE UNIQUE INDEX idx_phrase_balance_result_identity
              ON phrase_balance_scan_results(
                phrase_record_id, network, asset, public_address
              )
            ''');
            await db.execute('''
              CREATE TABLE phrase_balance_scan_runs (
                batch_id INTEGER PRIMARY KEY,
                status TEXT NOT NULL,
                last_completed_phrase_number INTEGER NOT NULL DEFAULT 0,
                completed_phrases INTEGER NOT NULL DEFAULT 0,
                total_phrases INTEGER NOT NULL DEFAULT 0,
                next_allowed_at TEXT,
                started_at TEXT,
                updated_at TEXT NOT NULL,
                finished_at TEXT
              )
            ''');
            await db.insert('phrase_balance_scan_runs', {
              'batch_id': 1,
              'status': 'completed',
              'last_completed_phrase_number': 2,
              'completed_phrases': 2,
              'total_phrases': 2,
              'next_allowed_at': null,
              'started_at': '2026-12-01T00:00:00.000Z',
              'updated_at': '2026-12-01T00:01:00.000Z',
              'finished_at': '2026-12-01T00:01:00.000Z',
            });
            await db.insert('phrase_balance_scan_results', {
              'id': 'old-result',
              'batch_id': 1,
              'phrase_record_id': 'phrase-1',
              'phrase_number': 1,
              'network': 'Ethereum',
              'asset': 'USDT',
              'address_type': 'ERC-20',
              'derivation_path': "m/44'/60'/0'/0/0",
              'public_address':
                  '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
              'token_contract_address':
                  '0xdAC17F958D2ee523a2206206994597C13D831ec7',
              'result_status': 'complete',
              'provider': 'old-provider',
              'checked_at': '2026-12-01T00:00:00.000Z',
              'atomic_amount': '1200000',
              'decimals': 6,
              'message': null,
            });
            await db.insert('phrase_balance_scan_results', {
              'id': 'old-tron-result',
              'batch_id': 1,
              'phrase_record_id': 'phrase-1',
              'phrase_number': 1,
              'network': 'TRON',
              'asset': 'USDT',
              'address_type': 'TRC-20',
              'derivation_path': "m/44'/195'/0'/0/0",
              'public_address': 'TPiD26cc1vptLxwYmw4waHTPCNgqtZ5SCX',
              'token_contract_address':
                  'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t',
              'result_status': 'complete',
              'provider': 'old-provider',
              'checked_at': '2026-12-01T00:00:00.000Z',
              'atomic_amount': '0',
              'decimals': 6,
              'message': null,
            });
          },
        ),
      );
      await legacy.close();
      legacy = null;

      upgraded = NoSecretDatabase.forTesting(databasePath: path);
      final db = await upgraded.database;
      final rows = await db.query('phrase_balance_scan_results');

      expect(rows, hasLength(2));
      final ethereumRow = rows.singleWhere((row) => row['id'] == 'old-result');
      expect(ethereumRow['atomic_amount'], '1200000');
      expect(ethereumRow['network_id'], 'eip155:1');
      expect(
        ethereumRow['asset_id'],
        'token:0xdac17f958d2ee523a2206206994597c13d831ec7',
      );
      expect(ethereumRow['derivation_profile'], 'BIP44-60');
      expect(ethereumRow['confirmed_atomic_amount'], isNull);
      expect(ethereumRow['pending_atomic_amount'], isNull);
      final tronRow = rows.singleWhere((row) => row['id'] == 'old-tron-result');
      expect(tronRow['network_id'], 'tron:mainnet');
      expect(
        tronRow['asset_id'],
        'token:TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t',
      );
      expect(tronRow['derivation_profile'], 'BIP44-195');
      expect(await db.query('provider_rate_limit_state'), isEmpty);
      final resultColumns = await db.rawQuery(
        "PRAGMA table_info('phrase_balance_scan_results')",
      );
      expect(resultColumns.any((row) => row['name'] == 'confirmed_atomic_amount'), isTrue);
      expect(resultColumns.any((row) => row['name'] == 'pending_atomic_amount'), isTrue);

      final indexes = await db.rawQuery(
        "PRAGMA index_list('phrase_balance_scan_results')",
      );
      expect(
        indexes.any(
          (row) => row['name'] == 'idx_phrase_balance_result_identity_v5',
        ),
        isTrue,
      );
      final migratedRun = (await db.query(
        'phrase_balance_scan_runs',
        where: 'batch_id = ?',
        whereArgs: [1],
      )).single;
      // v6 adds the plan marker but does not discard the old cursor until
      // repository.prepare() can compare it with the current address registry.
      expect(migratedRun['last_completed_phrase_number'], 2);
      expect(migratedRun['scan_plan_version'], '');

      final repository = PhraseBalanceScanRepository(database: upgraded);
      final reconciled = await repository.prepare(1, [
        <String, Object?>{'phrase_number': 1},
        <String, Object?>{'phrase_number': 2},
      ]);
      expect(reconciled.lastCompletedPhraseNumber, 0);
      expect(reconciled.status, 'paused');
      expect(reconciled.scanPlanVersion, isNotEmpty);
      expect(await repository.listResults(1), hasLength(2));
    } finally {
      await legacy?.close();
      await upgraded?.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });
}
