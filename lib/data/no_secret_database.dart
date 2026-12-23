import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Local metadata database. Secret-bearing columns contain AES-GCM envelopes,
/// not plaintext. This is field-level encryption, not SQLCipher encryption of
/// the entire SQLite file.
class NoSecretDatabase {
  NoSecretDatabase._([this._databasePath]);

  /// Test-only constructor. Production code must use [instance].
  factory NoSecretDatabase.forTesting({required String databasePath}) =>
      NoSecretDatabase._(databasePath);

  static final NoSecretDatabase instance = NoSecretDatabase._();
  static const int schemaVersion = 7;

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
    if (oldVersion < 3 && newVersion >= 3) {
      await _upgradePhrasePositions(db);
    }
    if (oldVersion < 4 && newVersion >= 4) {
      await _createPhraseBalanceScanTables(db);
    }
    if (oldVersion < 5 && newVersion >= 5) {
      await _upgradePhraseBalanceScanIdentity(db);
    }
    if (oldVersion < 6 && newVersion >= 6) {
      await _upgradePhraseBalanceScanPlan(db);
    }
    if (oldVersion < 7 && newVersion >= 7) {
      await _upgradeStage921(db);
    }
  }

  Future<void> _upgradePhraseBalanceScanIdentity(Database db) async {
    // Keep every prior result. New columns make the chain, token contract and
    // derivation profile explicit so same-symbol assets cannot overwrite one
    // another when more networks are added.
    if (!await _hasColumn(db, 'phrase_balance_scan_results', 'network_id')) {
      await db.execute(
        "ALTER TABLE phrase_balance_scan_results ADD COLUMN network_id TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!await _hasColumn(db, 'phrase_balance_scan_results', 'asset_id')) {
      await db.execute(
        "ALTER TABLE phrase_balance_scan_results ADD COLUMN asset_id TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!await _hasColumn(db, 'phrase_balance_scan_results', 'derivation_profile')) {
      await db.execute(
        "ALTER TABLE phrase_balance_scan_results ADD COLUMN derivation_profile TEXT NOT NULL DEFAULT ''",
      );
    }

    await db.execute('''
      UPDATE phrase_balance_scan_results
      SET network_id = CASE network
        WHEN 'Bitcoin' THEN 'bip122:000000000019d6689c085ae165831e93'
        WHEN 'Ethereum' THEN 'eip155:1'
        WHEN 'BNB Smart Chain' THEN 'eip155:56'
        WHEN 'TRON' THEN 'tron:mainnet'
        WHEN 'HyperEVM' THEN 'eip155:999'
        WHEN 'HyperCore' THEN 'hyperliquid:core'
        WHEN 'Solana' THEN 'solana:mainnet'
        WHEN 'XRP Ledger' THEN 'xrpl:mainnet'
        WHEN 'Zcash' THEN 'zcash:mainnet'
        WHEN 'Dogecoin' THEN 'doge:mainnet'
        WHEN 'Bitcoin Cash' THEN 'bch:mainnet'
        WHEN 'Litecoin' THEN 'ltc:mainnet'
        WHEN 'Cardano' THEN 'cardano:mainnet'
        WHEN 'Stellar' THEN 'stellar:public'
        WHEN 'NEAR' THEN 'near:mainnet'
        ELSE 'unknown:' || lower(replace(network, ' ', '-'))
      END
      WHERE network_id = ''
    ''');
    await db.execute('''
      UPDATE phrase_balance_scan_results
      SET asset_id = CASE
        WHEN token_contract_address IS NOT NULL AND token_contract_address <> ''
          THEN 'token:' || CASE
            WHEN network = 'Ethereum' THEN lower(token_contract_address)
            ELSE token_contract_address
          END
        ELSE 'native:' || asset
      END
      WHERE asset_id = ''
    ''');
    await db.execute('''
      UPDATE phrase_balance_scan_results
      SET derivation_profile = CASE
        WHEN instr(derivation_path, char(39) || '/0/') > 0
          THEN substr(derivation_path, 1,
            instr(derivation_path, char(39) || '/0/'))
        ELSE derivation_path
      END
      WHERE derivation_profile = ''
    ''');

    await db.execute(
      'DROP INDEX IF EXISTS idx_phrase_balance_result_identity',
    );
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_phrase_balance_result_identity_v5
      ON phrase_balance_scan_results(
        phrase_record_id, network_id, asset_id, derivation_profile,
        derivation_path, public_address
      )
    ''');
  }


  Future<void> _upgradeStage921(Database db) async {
    await _createProviderRateLimitTable(db);

    if (!await _hasColumn(
      db,
      'phrase_balance_scan_results',
      'confirmed_atomic_amount',
    )) {
      await db.execute(
        'ALTER TABLE phrase_balance_scan_results '
        'ADD COLUMN confirmed_atomic_amount TEXT',
      );
    }
    if (!await _hasColumn(
      db,
      'phrase_balance_scan_results',
      'pending_atomic_amount',
    )) {
      await db.execute(
        'ALTER TABLE phrase_balance_scan_results '
        'ADD COLUMN pending_atomic_amount TEXT',
      );
    }

    // v6 derived a profile-like value from a path prefix. In particular,
    // Ethereum paths were stored as m/44'/60'/0', whereas runtime addresses
    // need the stable profile ID BIP44-60. Canonicalise known supported paths.
    // Unknown paths are left untouched rather than guessed.
    final rows = await db.query(
      'phrase_balance_scan_results',
      columns: [
        'id', 'phrase_record_id', 'network_id', 'asset_id',
        'network', 'derivation_path', 'derivation_profile',
        'public_address', 'result_status',
      ],
    );
    final groups = <String, List<Map<String, Object?>>>{};
    final canonicalById = <String, String>{};
    for (final row in rows) {
      final profile = _canonicalProfileForLegacyRow(
        row['network'] as String? ?? '',
        row['derivation_path'] as String? ?? '',
      );
      if (profile == null) continue;
      final id = row['id'] as String;
      canonicalById[id] = profile;
      final key = <String>[
        row['phrase_record_id'] as String? ?? '',
        row['network_id'] as String? ?? '',
        row['asset_id'] as String? ?? '',
        profile,
        row['derivation_path'] as String? ?? '',
        row['public_address'] as String? ?? '',
      ].join('\u001f');
      groups.putIfAbsent(key, () => <Map<String, Object?>>[]).add(row);
    }

    for (final group in groups.values) {
      if (group.length == 1) {
        final row = group.single;
        final id = row['id'] as String;
        final profile = canonicalById[id]!;
        if (row['derivation_profile'] != profile) {
          await db.update(
            'phrase_balance_scan_results',
            {'derivation_profile': profile},
            where: 'id = ?',
            whereArgs: [id],
          );
        }
        continue;
      }

      // Preserve duplicate historical rows without violating the existing
      // unique identity index. Prefer an already-canonical row, otherwise a
      // successful final response, and retain all other rows under an
      // explicit legacy identity for audit.
      group.sort((a, b) {
        final aCanonical = a['derivation_profile'] == canonicalById[a['id']];
        final bCanonical = b['derivation_profile'] == canonicalById[b['id']];
        if (aCanonical != bCanonical) return aCanonical ? -1 : 1;
        final aComplete = a['result_status'] == 'complete' ||
            a['result_status'] == 'accountNotFound';
        final bComplete = b['result_status'] == 'complete' ||
            b['result_status'] == 'accountNotFound';
        if (aComplete != bComplete) return aComplete ? -1 : 1;
        return (a['id'] as String).compareTo(b['id'] as String);
      });
      final canonicalRow = group.first;
      final canonicalId = canonicalRow['id'] as String;
      final canonicalProfile = canonicalById[canonicalId]!;
      if (canonicalRow['derivation_profile'] != canonicalProfile) {
        await db.update(
          'phrase_balance_scan_results',
          {'derivation_profile': canonicalProfile},
          where: 'id = ?',
          whereArgs: [canonicalId],
        );
      }
      for (final row in group.skip(1)) {
        final id = row['id'] as String;
        await db.update(
          'phrase_balance_scan_results',
          {'derivation_profile': 'legacy-duplicate:$id'},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    }
  }

  String? _canonicalProfileForLegacyRow(String network, String path) {
    final bitcoin = RegExp(r"^m/(44|49|84)'/0'/[0-9]+'/0/[0-9]+$")
        .firstMatch(path);
    if (network == 'Bitcoin' && bitcoin != null) {
      return 'BIP${bitcoin.group(1)}-0';
    }
    if (network == 'Ethereum' ||
        network == 'BNB Smart Chain' ||
        network == 'HyperEVM') {
      if (RegExp(r"^m/44'/60'/[0-9]+'/0/[0-9]+$").hasMatch(path)) {
        return 'BIP44-60';
      }
    }
    if (network == 'TRON' &&
        RegExp(r"^m/44'/195'/[0-9]+'/0/[0-9]+$").hasMatch(path)) {
      return 'BIP44-195';
    }
    return null;
  }

  Future<void> _createProviderRateLimitTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS provider_rate_limit_state (
        provider TEXT PRIMARY KEY,
        interval_ms INTEGER NOT NULL,
        next_allowed_at TEXT,
        blocked INTEGER NOT NULL DEFAULT 0 CHECK(blocked IN (0, 1)),
        updated_at TEXT NOT NULL
      )
    ''');
  }

  Future<void> _upgradePhraseBalanceScanPlan(Database db) async {
    // The cursor is meaningful only for the exact set of addresses that was
    // scanned. The repository compares this marker with the current registry
    // and rewinds to phrase 1 on the first open after a scan-plan change. This
    // migration deliberately preserves every saved result row.
    await _createPhraseBalanceScanTables(db);
    if (!await _hasColumn(
      db,
      'phrase_balance_scan_runs',
      'scan_plan_version',
    )) {
      await db.execute(
        "ALTER TABLE phrase_balance_scan_runs "
        "ADD COLUMN scan_plan_version TEXT NOT NULL DEFAULT ''",
      );
    }
  }

  Future<bool> _hasColumn(DatabaseExecutor db, String table, String column) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    return columns.any((row) => row['name'] == column);
  }

  Future<void> _upgradePhrasePositions(Database db) async {
    // Older test/legacy databases may not have the fingerprint tombstone
    // table. Create it before backfilling current records.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS generated_phrase_fingerprints (
        fingerprint TEXT PRIMARY KEY,
        first_seen_at TEXT NOT NULL,
        deleted_at TEXT
      )
    ''');

    if (!await _hasColumn(db, 'generated_phrase_records', 'phrase_number')) {
      await db.execute(
        'ALTER TABLE generated_phrase_records ADD COLUMN phrase_number INTEGER',
      );
    }
    if (!await _hasColumn(db, 'generated_phrase_fingerprints', 'batch_id')) {
      await db.execute(
        'ALTER TABLE generated_phrase_fingerprints ADD COLUMN batch_id INTEGER',
      );
    }
    if (!await _hasColumn(db, 'generated_phrase_fingerprints', 'phrase_number')) {
      await db.execute(
        'ALTER TABLE generated_phrase_fingerprints ADD COLUMN phrase_number INTEGER',
      );
    }

    // Preserve the insertion order of all still-present legacy phrases. Old
    // tombstones that were deleted before this migration have no batch/position
    // metadata in the v2 schema, so their original position cannot be
    // reconstructed; they continue to block duplicate generation globally.
    final batches = await db.query(
      'generated_batches',
      columns: ['id'],
      orderBy: 'batch_number ASC',
    );
    for (final batch in batches) {
      final batchId = batch['id'] as int;
      final records = await db.query(
        'generated_phrase_records',
        columns: ['id', 'fingerprint', 'created_at'],
        where: 'batch_id = ?',
        whereArgs: [batchId],
        orderBy: 'created_at ASC, rowid ASC',
      );
      for (var index = 0; index < records.length; index++) {
        final record = records[index];
        final phraseNumber = index + 1;
        final fingerprint = record['fingerprint'] as String;
        final createdAt = record['created_at'] as String;
        await db.update(
          'generated_phrase_records',
          {'phrase_number': phraseNumber},
          where: 'id = ?',
          whereArgs: [record['id']],
        );
        await db.insert(
          'generated_phrase_fingerprints',
          {
            'fingerprint': fingerprint,
            'first_seen_at': createdAt,
            'batch_id': batchId,
            'phrase_number': phraseNumber,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        await db.update(
          'generated_phrase_fingerprints',
          {'batch_id': batchId, 'phrase_number': phraseNumber},
          where: 'fingerprint = ?',
          whereArgs: [fingerprint],
        );
      }
    }

    await _applyV3Indexes(db);
  }

  Future<void> _applyV3Indexes(DatabaseExecutor db) async {
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_generated_phrase_batch_number
      ON generated_phrase_records(batch_id, phrase_number)
      WHERE phrase_number IS NOT NULL
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_generated_fingerprint_batch_number
      ON generated_phrase_fingerprints(batch_id, phrase_number)
      WHERE batch_id IS NOT NULL AND phrase_number IS NOT NULL
    ''');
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
        phrase_number INTEGER,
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
        deleted_at TEXT,
        batch_id INTEGER,
        phrase_number INTEGER
      )
    ''');
    await _applyV3Indexes(db);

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

    await _createPhraseBalanceScanTables(db);
    await _createProviderRateLimitTable(db);
    await _applyV2Guards(db);
  }

  Future<void> _createPhraseBalanceScanTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS phrase_balance_scan_runs (
        batch_id INTEGER PRIMARY KEY,
        status TEXT NOT NULL CHECK(status IN ('in_progress', 'paused', 'completed')),
        last_completed_phrase_number INTEGER NOT NULL DEFAULT 0,
        completed_phrases INTEGER NOT NULL DEFAULT 0,
        total_phrases INTEGER NOT NULL DEFAULT 0,
        next_allowed_at TEXT,
        started_at TEXT,
        updated_at TEXT NOT NULL,
        finished_at TEXT,
        scan_plan_version TEXT NOT NULL DEFAULT '',
        FOREIGN KEY(batch_id) REFERENCES generated_batches(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS phrase_balance_scan_results (
        id TEXT PRIMARY KEY,
        batch_id INTEGER NOT NULL,
        phrase_record_id TEXT NOT NULL,
        phrase_number INTEGER NOT NULL,
        network_id TEXT NOT NULL DEFAULT '',
        asset_id TEXT NOT NULL DEFAULT '',
        derivation_profile TEXT NOT NULL DEFAULT '',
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
        confirmed_atomic_amount TEXT,
        pending_atomic_amount TEXT,
        decimals INTEGER,
        message TEXT
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_phrase_balance_result_identity_v5
      ON phrase_balance_scan_results(
        phrase_record_id, network_id, asset_id, derivation_profile,
        derivation_path, public_address
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_phrase_balance_result_batch_phrase
      ON phrase_balance_scan_results(batch_id, phrase_number)
    ''');
  }

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
