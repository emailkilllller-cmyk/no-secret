import 'dart:io';

import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/generated_phrase_repository.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/security/phrase_generation_service.dart';
import 'package:no_secret/security/secret_crypto_service.dart';
import 'package:no_secret/security/secret_key_provider.dart';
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
  late GeneratedPhraseRepository repository;
  late SecretCryptoService crypto;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'no_secret_db_test_',
    );
    database = NoSecretDatabase.forTesting(
      databasePath: p.join(temporaryDirectory.path, 'test.db'),
    );
    crypto = SecretCryptoService(_MemoryKeyProvider());
    repository = GeneratedPhraseRepository(crypto: crypto, database: database);
    await database.database;
  });

  tearDown(() async {
    await database.close();
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test(
    'a batch accepts exactly 100 records and refuses a 101st record',
    () async {
      final batch = await repository.getOrCreateActiveBatch(wordCount: 12);
      for (var index = 0; index < 100; index++) {
        final result = await repository.addPhraseIfUnique(
          batchId: batch.id,
          phrase: 'unique phrase fixture $index',
        );
        expect(result, PhraseInsertResult.inserted);
      }

      expect(await repository.phraseCount(batch.id), 100);
      expect(
        await repository.addPhraseIfUnique(
          batchId: batch.id,
          phrase: 'the forbidden 101st phrase',
        ),
        PhraseInsertResult.batchFull,
      );

      // The database trigger must enforce the cap even if a future code path
      // bypasses GeneratedPhraseRepository.
      final rawDatabase = await database.database;
      await expectLater(
        rawDatabase.insert('generated_phrase_records', {
          'id': 'raw-overflow-record',
          'batch_id': batch.id,
          'encrypted_phrase': 'not-a-real-envelope',
          'fingerprint': 'raw-overflow-fingerprint',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        }),
        throwsA(anything),
      );

      await repository.completeBatch(batch.id);
      // A completed batch cannot be reopened by a direct database update.
      await expectLater(
        rawDatabase.update(
          'generated_batches',
          {'status': 'in_progress'},
          where: 'id = ?',
          whereArgs: [batch.id],
        ),
        throwsA(anything),
      );

      final completedRows = await repository.listEncryptedRecords(batch.id);
      await repository.deletePhrase(completedRows.first['id'] as String);
      // Idempotent completion remains a no-op even if a user later deletes
      // one visible phrase from a batch that had already been completed.
      await repository.completeBatch(batch.id);

      final nextBatch = await repository.getOrCreateActiveBatch(wordCount: 12);
      expect(nextBatch.batchNumber, batch.batchNumber + 1);
      expect(nextBatch.completedCount, 0);
    },
  );

  test(
    'phrase numbers remain stable after deletion and are not reused',
    () async {
      final batch = await repository.getOrCreateActiveBatch(wordCount: 12);
      for (var index = 1; index <= 4; index++) {
        expect(
          await repository.addPhraseIfUnique(
            batchId: batch.id,
            phrase: 'numbered phrase fixture $index',
          ),
          PhraseInsertResult.inserted,
        );
      }

      var rows = await repository.listEncryptedRecords(batch.id);
      expect(rows.map((row) => row['phrase_number']).toList(), [1, 2, 3, 4]);
      await repository.deletePhrase(rows[1]['id'] as String);

      expect(
        await repository.addPhraseIfUnique(
          batchId: batch.id,
          phrase: 'numbered phrase fixture 5',
        ),
        PhraseInsertResult.inserted,
      );
      rows = await repository.listEncryptedRecords(batch.id);
      expect(rows.map((row) => row['phrase_number']).toList(), [1, 3, 4, 5]);

      final rawDatabase = await database.database;
      final deletedTombstone = await rawDatabase.query(
        'generated_phrase_fingerprints',
        columns: ['batch_id', 'phrase_number', 'deleted_at'],
        where: 'deleted_at IS NOT NULL',
      );
      expect(deletedTombstone, hasLength(1));
      expect(deletedTombstone.single['batch_id'], batch.id);
      expect(deletedTombstone.single['phrase_number'], 2);
    },
  );

  test(
    'database rejects direct completion before the batch reaches 100',
    () async {
      final batch = await repository.getOrCreateActiveBatch(wordCount: 12);
      final rawDatabase = await database.database;
      await expectLater(
        rawDatabase.update(
          'generated_batches',
          {'status': 'completed'},
          where: 'id = ?',
          whereArgs: [batch.id],
        ),
        throwsA(anything),
      );
      expect((await repository.getActiveBatch())?.id, batch.id);
    },
  );

  test(
    'fingerprint tombstone blocks a deleted phrase in later batches',
    () async {
      const repeatedPhrase =
          'same test phrase that must never be generated twice';
      final firstBatch = await repository.getOrCreateActiveBatch(
        wordCount: 12,
      );
      expect(
        await repository.addPhraseIfUnique(
          batchId: firstBatch.id,
          phrase: repeatedPhrase,
        ),
        PhraseInsertResult.inserted,
      );
      expect(
        await repository.addPhraseIfUnique(
          batchId: firstBatch.id,
          phrase: repeatedPhrase,
        ),
        PhraseInsertResult.duplicate,
      );

      final fingerprint = await crypto.fingerprintPhrase(repeatedPhrase);
      await repository.deletePhrase('${firstBatch.id}_$fingerprint');

      for (var index = 0; index < 100; index++) {
        expect(
          await repository.addPhraseIfUnique(
            batchId: firstBatch.id,
            phrase: 'first batch filler $index',
          ),
          PhraseInsertResult.inserted,
        );
      }
      await repository.completeBatch(firstBatch.id);

      final secondBatch = await repository.getOrCreateActiveBatch(
        wordCount: 12,
      );
      expect(
        await repository.addPhraseIfUnique(
          batchId: secondBatch.id,
          phrase: repeatedPhrase,
        ),
        PhraseInsertResult.duplicate,
      );
      expect(await repository.phraseCount(secondBatch.id), 0);
    },
  );

  test(
    'phrase ciphertext is bound to its record and batch context',
    () async {
      const phrase = 'context-bound test phrase only';
      final batch = await repository.getOrCreateActiveBatch(wordCount: 12);
      await repository.addPhraseIfUnique(batchId: batch.id, phrase: phrase);
      final rows = await repository.listEncryptedRecords(batch.id);
      final record = rows.single;

      expect(
        await repository.revealPhrase(
          recordId: record['id'] as String,
          batchId: record['batch_id'] as int,
          encryptedEnvelope: record['encrypted_phrase'] as String,
        ),
        phrase,
      );
      await expectLater(
        repository.revealPhrase(
          recordId: record['id'] as String,
          batchId: batch.id + 1,
          encryptedEnvelope: record['encrypted_phrase'] as String,
        ),
        throwsA(anything),
      );

      final rawDatabase = await database.database;
      final interruptedBatchId = await rawDatabase.insert(
        'generated_batches',
        {
          'batch_number': batch.batchNumber + 1,
          'word_count': 12,
          'status': 'interrupted',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      );
      await expectLater(
        rawDatabase.update(
          'generated_phrase_records',
          {'batch_id': interruptedBatchId},
          where: 'id = ?',
          whereArgs: [record['id']],
        ),
        throwsA(anything),
      );
    },
  );

  test(
    'generation pauses and resumes the same batch without a duplicate run',
    () async {
      final service = PhraseGenerationService(repository);
      var pauseAfter = 3;
      final firstRun = await service.generateOrResumeBatch(
        wordCount: 12,
        shouldPause: () => false,
        onProgress: (completed, total) {
          if (completed >= pauseAfter) {
            PhraseGenerationService.requestPause();
          }
        },
      );
      expect(firstRun.paused, isTrue);
      expect(firstRun.batch.completedCount, 3);
      expect(firstRun.batch.status, 'interrupted');
      expect((await repository.getActiveBatch())?.status, 'interrupted');
      expect(PhraseGenerationService.isRunning, isFalse);

      pauseAfter = 101;
      final secondRun = await service.generateOrResumeBatch(
        wordCount: 12,
        shouldPause: () => false,
        onProgress: (completed, total) {
          if (completed >= pauseAfter) {
            PhraseGenerationService.requestPause();
          }
        },
      );
      expect(secondRun.paused, isFalse);
      expect(secondRun.batch.id, firstRun.batch.id);
      expect(secondRun.batch.status, 'completed');
      expect(secondRun.batch.completedCount, 100);
      final generatedRows = await repository.listEncryptedRecords(
        secondRun.batch.id,
      );
      final sample = generatedRows.first;
      final samplePhrase = await repository.revealPhrase(
        recordId: sample['id'] as String,
        batchId: sample['batch_id'] as int,
        encryptedEnvelope: sample['encrypted_phrase'] as String,
      );
      expect(samplePhrase.split(' '), hasLength(12));
      expect(bip39.validateMnemonic(samplePhrase), isTrue);
    },
  );

  test(
    '24-word generation produces a valid 24-word BIP-39 mnemonic',
    () async {
      final service = PhraseGenerationService(repository);
      final result = await service.generateOrResumeBatch(
        wordCount: 24,
        shouldPause: () => false,
        onProgress: (completed, total) {
          if (completed == 1) PhraseGenerationService.requestPause();
        },
      );
      expect(result.paused, isTrue);
      expect(result.batch.completedCount, 1);
      final records = await repository.listEncryptedRecords(result.batch.id);
      final sample = records.single;
      final phrase = await repository.revealPhrase(
        recordId: sample['id'] as String,
        batchId: sample['batch_id'] as int,
        encryptedEnvelope: sample['encrypted_phrase'] as String,
      );
      expect(phrase.split(' '), hasLength(24));
      expect(bip39.validateMnemonic(phrase), isTrue);
    },
  );

  test(
    'a concurrent generator invocation is rejected by the process lock',
    () async {
      final service = PhraseGenerationService(repository);
      final firstRun = service.generateOrResumeBatch(
        wordCount: 12,
        shouldPause: () => false,
        onProgress: (completed, total) {
          if (completed == 0) PhraseGenerationService.requestPause();
        },
      );

      await expectLater(
        service.generateOrResumeBatch(
          wordCount: 12,
          shouldPause: () => false,
          onProgress: (completed, total) {},
        ),
        throwsA(isA<StateError>()),
      );

      final paused = await firstRun;
      expect(paused.paused, isTrue);
      expect(PhraseGenerationService.isRunning, isFalse);
    },
  );

  test(
    'v1 database migration preserves old batches and serializes active work',
    () async {
      final oldPath = p.join(temporaryDirectory.path, 'legacy_v1.db');
      final oldDatabase = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE generated_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_number INTEGER NOT NULL UNIQUE,
                word_count INTEGER NOT NULL,
                status TEXT NOT NULL,
                created_at TEXT NOT NULL,
                completed_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE generated_phrase_records (
                id TEXT PRIMARY KEY,
                batch_id INTEGER NOT NULL,
                encrypted_phrase TEXT NOT NULL,
                fingerprint TEXT NOT NULL UNIQUE,
                created_at TEXT NOT NULL,
                deleted_at TEXT
              )
            ''');
          },
        ),
      );

      for (var batchNumber = 1; batchNumber <= 2; batchNumber++) {
        await oldDatabase.insert('generated_batches', {
          'batch_number': batchNumber,
          'word_count': 12,
          'status': 'in_progress',
          'created_at': DateTime.utc(2026, 1, batchNumber).toIso8601String(),
        });
      }
      for (var index = 0; index < 101; index++) {
        await oldDatabase.insert('generated_phrase_records', {
          'id': 'legacy_record_$index',
          'batch_id': 1,
          'encrypted_phrase': 'legacy-ciphertext-$index',
          'fingerprint': 'legacy-fingerprint-$index',
          'created_at': DateTime.utc(2026, 1, 1)
              .add(Duration(seconds: index))
              .toIso8601String(),
        });
      }
      await oldDatabase.close();

      final upgradedDatabase = NoSecretDatabase.forTesting(
        databasePath: oldPath,
      );
      final upgraded = await upgradedDatabase.database;
      final rows = await upgraded.query(
        'generated_batches',
        columns: ['batch_number', 'status'],
        orderBy: 'batch_number ASC',
      );
      expect(rows, [
        {'batch_number': 1, 'status': 'completed'},
        {'batch_number': 2, 'status': 'interrupted'},
        {'batch_number': 3, 'status': 'interrupted'},
      ]);

      final migratedResumable = await GeneratedPhraseRepository(
        crypto: crypto,
        database: upgradedDatabase,
      ).getActiveBatch();
      expect(migratedResumable?.batchNumber, 2);
      expect(migratedResumable?.status, 'interrupted');

      final retainedCounts = await upgraded.rawQuery('''
        SELECT b.batch_number, COUNT(r.id) AS phrase_count
        FROM generated_batches b
        LEFT JOIN generated_phrase_records r ON r.batch_id = b.id
        GROUP BY b.id ORDER BY b.batch_number ASC
      ''');
      expect(
        retainedCounts.map((row) => row['phrase_count']).toList(),
        [100, 0, 1],
      );
      final migratedPositions = await upgraded.rawQuery('''
        SELECT MIN(phrase_number) AS first_number,
               MAX(phrase_number) AS last_number,
               COUNT(phrase_number) AS numbered_count
        FROM generated_phrase_records WHERE batch_id = 1
      ''');
      expect(migratedPositions.single['first_number'], 1);
      expect(migratedPositions.single['last_number'], 100);
      expect(migratedPositions.single['numbered_count'], 100);

      final guards = await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type IN ('index', 'trigger')",
      );
      final guardNames = guards.map((row) => row['name']).toSet();
      expect(guardNames, contains('idx_single_in_progress_batch'));
      expect(guardNames, contains('trg_generated_phrase_insert_guard'));
      expect(guardNames, contains('trg_generated_phrase_batch_update_guard'));
      expect(guardNames, contains('trg_generated_batch_status_transition_guard'));
      expect(guardNames, contains('trg_generated_batch_completion_guard'));

      final upgradedRepository = GeneratedPhraseRepository(
        crypto: crypto,
        database: upgradedDatabase,
      );
      final resumable = await upgradedRepository.getOrCreateActiveBatch(
        wordCount: 12,
      );
      expect(resumable.batchNumber, 2);
      expect(resumable.status, 'in_progress');

      // Only one batch may be active, even if callers bypass the repository.
      await expectLater(
        upgraded.insert('generated_batches', {
          'batch_number': 4,
          'word_count': 12,
          'status': 'in_progress',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        }),
        throwsA(anything),
      );
      await upgradedDatabase.close();
    },
  );
}
