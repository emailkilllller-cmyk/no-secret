import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Local metadata database. Secret-bearing columns contain AES-GCM envelopes,
/// not plaintext. This is field-level encryption, not SQLCipher encryption of
/// the entire SQLite file.
class NoSecretDatabase {
  NoSecretDatabase._();
  static final NoSecretDatabase instance = NoSecretDatabase._();

  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final directory = await getDatabasesPath();
    final path = p.join(directory, 'no_secret_v1.db');
    _database = await openDatabase(
      path,
      version: 1,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: _createSchema,
    );
    return _database!;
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
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
