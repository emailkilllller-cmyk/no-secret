import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Local metadata database. Secret-bearing columns contain AES-GCM envelopes,
/// not plaintext. This is field-level encryption, not SQLCipher encryption of
/// the entire SQLite file.
class NoSecretDatabase {
  NoSecretDatabase._({String? databasePath})
      : _databasePath = databasePath;

  /// Test-only constructor. Production code must use [instance].
  factory NoSecretDatabase.forTesting({required String databasePath}) =>
      NoSecretDatabase._(databasePath: databasePath);

  static final NoSecretDatabase instance = NoSecretDatabase._();
  static const int schemaVersion = 2;

  final String? _databasePath;
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final path = _databasePath ??
        p.join(await getDatabasesPath(), 'no_secret_v1.db');
    _database = await openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: _createSchema,
      onUpgrade: _upgradeSchema,
    );
    return _database!;
  }

  Future<void> _upgradeSchema(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2 && newVersion >= 2) {
      // Keep the oldest legacy active batch active. Preserve later unfinished
      // batches as interrupted; they can be resumed in batch-number order.
      await db.execute('''
        UPDATE generated_batches
        SET status = 'interrupted'
        WHERE status = 'in_progress'
          AND id NOT IN (
            SELECT id FROM generated_batches
            WHERE status = 'in_progress'
            ORDER BY batch_number ASC
            LIMIT 1
          )
      ''');
      await _normalizeLegacyBatchOverflow(db);
      await _applyV2Guards(db);
    }
  }

  Future<void> _normalizeLegacyBatchOverflow(Database db) async {
    final batches = await db.query(
      'generated_batches',
      columns: ['id', 'batch_number', 'word_count', 'status', 'created_at'],
      orderBy: 'batch_number ASC',
    );
    final maxRows = await db.rawQuery(
      'SELECT COALESCE(MAX(batch_number), 0) AS last_number FROM generated_batches',
    );
    var nextBatchNumber = (maxRows.first['last_number'] as int) + 1;

    for (final batch in batches) {
      final batchId = batch['id'] as int;
      final records = await db.query(
        'generated_phrase_records',
        columns: ['id', 'created_at'],
        where: 'batch_id = ?',
        whereArgs: [batchId],
        orderBy: 'created_at ASC, id ASC',
      );
      if (records.length < 100) continue;

      // The first 100 remain in the original batch. Overflow records are moved
      // into newly numbered batches without changing their encrypted payloads,
      // fingerprints, or stable record IDs.
      final chunks = <List<Map<String, Object?>>>[];
      for (var offset = 100; offset < records.length; offset += 100) {
        final end = (offset + 100 < records.length)
            ? offset + 100
            : records.length;
        chunks.add(records.sublist(offset, end));
      }

      if (batch['status'] != 'completed') {
        await db.update(
          'generated_batches',
          {
            'status': 'completed',
            'completed_at': DateTime.now().toUtc().toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [batchId],
        );
      }

      for (final chunk in chunks) {
        final isFull = chunk.length == 100;
        final createdAt = chunk.first['created_at'] as String;
        final newBatchId = await db.insert('generated_batches', {
          'batch_number': nextBatchNumber++,
          'word_count': batch['word_count'],
          'status': isFull ? 'completed' : 'interrupted',
          'created_at': createdAt,
          'completed_at': isFull ? DateTime.now().toUtc().toIso8601String() : null,
        });
        final recordIds = chunk.map((row) => row['id']).toList();
        final placeholders = List.filled(recordIds.length, '?').join(', ');
        await db.rawUpdate(
          'UPDATE generated_phrase_records SET batch_id = ? '
          'WHERE id IN ($placeholders)',
          [newBatchId, ...recordIds],
        );
      }
    }
  }

  Future<void> _applyV2Guards(Database db) async {
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_single_in_progress_batch
      ON generated_batches(status)
      WHERE status = 'in_progress'
    ''');

    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_generated_phrase_insert_guard
      BEFORE INSERT ON generated_phrase_records
      BEGIN
        SELECT CASE
          WHEN NOT EXISTS (
            SELECT 1 FROM generated_batches
            WHERE id = NEW.batch_id AND status = 'in_progress'
          ) THEN RAISE(ABORT, 'batch_not_active')
        END;
        SELECT CASE
          WHEN (SELECT COUNT(*) FROM generated_phrase_records
                WHERE batch_id = NEW.batch_id) >= 100
          THEN RAISE(ABORT, 'batch_limit_100')
        END;
      END
    ''');

    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_generated_phrase_batch_update_guard
      BEFORE UPDATE OF batch_id ON generated_phrase_records
      WHEN NEW.batch_id <> OLD.batch_id
      BEGIN
        SELECT CASE
          WHEN NOT EXISTS (
            SELECT 1 FROM generated_batches
            WHERE id = NEW.batch_id AND status = 'in_progress'
          ) THEN RAISE(ABORT, 'target_batch_not_active')
        END;
        SELECT CASE
          WHEN (SELECT COUNT(*) FROM generated_phrase_records
                WHERE batch_id = NEW.batch_id) >= 100
          THEN RAISE(ABORT, 'target_batch_limit_100')
        END;
      END
    ''');

    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_generated_batch_status_transition_guard
      BEFORE UPDATE OF status ON generated_batches
      WHEN NEW.status <> OLD.status
        AND NOT (
          (OLD.status = 'in_progress'
            AND NEW.status IN ('completed', 'interrupted'))
          OR (OLD.status = 'interrupted' AND NEW.status = 'in_progress')
        )
      BEGIN
        SELECT RAISE(ABORT, 'invalid_batch_status_transition');
      END
    ''');

    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_generated_batch_completion_guard
      BEFORE UPDATE OF status ON generated_batches
      WHEN NEW.status = 'completed' AND OLD.status <> 'completed'
      BEGIN
        SELECT CASE
          WHEN (SELECT COUNT(*) FROM generated_phrase_records
                WHERE batch_id = NEW.id) <> 100
          THEN RAISE(ABORT, 'batch_requires_exactly_100_phrases')
        END;
      END
    ''');
  }

  Future<void> _createSchema(Database db, int version) async {
    await db.execute('''
      CREATE TABLE wallets (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        wallet_type TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE wallet_secret_records (
        id TEXT PRIMARY KEY,
        wallet_id TEXT NOT NULL,
        encrypted_payload TEXT NOT NULL,
        created_at TEXT NOT NULL,
        FOREIGN KEY(wallet_id) REFERENCES wallets(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_wallet_secret_wallet ON wallet_secret_records(wallet_id)',
    );

    await db.execute('''
      CREATE TABLE generated_batches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        batch_number INTEGER NOT NULL UNIQUE,
        word_count INTEGER NOT NULL CHECK(word_count IN (12, 24)),
        status TEXT NOT NULL CHECK(status IN ('in_progress', 'completed', 'interrupted')),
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
        deleted_at TEXT,
        FOREIGN KEY(batch_id) REFERENCES generated_batches(id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_generated_phrase_batch ON generated_phrase_records(batch_id)',
    );

    // Tombstones are separate so deleting the visible phrase never permits
    // the same phrase to be generated again.
    await db.execute('''
      CREATE TABLE generated_phrase_fingerprints (
        fingerprint TEXT PRIMARY KEY,
        first_seen_at TEXT NOT NULL,
        deleted_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE balance_check_runs (
        id TEXT PRIMARY KEY,
        wallet_id TEXT NOT NULL,
        started_at TEXT NOT NULL,
        finished_at TEXT,
        status TEXT NOT NULL,
        FOREIGN KEY(wallet_id) REFERENCES wallets(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE balance_snapshots (
        id TEXT PRIMARY KEY,
        check_run_id TEXT NOT NULL,
        network TEXT NOT NULL,
        asset_id TEXT NOT NULL,
        public_address TEXT NOT NULL,
        quantity TEXT NOT NULL,
        price_usd TEXT,
        checked_at TEXT NOT NULL,
        FOREIGN KEY(check_run_id) REFERENCES balance_check_runs(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_balance_snapshot_run ON balance_snapshots(check_run_id)',
    );

    await _applyV2Guards(db);
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
