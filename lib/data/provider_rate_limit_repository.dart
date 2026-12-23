import 'package:sqflite/sqflite.dart';

import '../security/adaptive_rate_limiter.dart';
import 'no_secret_database.dart';

/// SQLite-backed provider throttle state. It contains only provider identifiers
/// and timing/access-control metadata, never wallet data or API credentials.
class ProviderRateLimitRepository implements AdaptiveRateLimitStateStore {
  ProviderRateLimitRepository({NoSecretDatabase? database})
      : _database = database ?? NoSecretDatabase.instance;

  final NoSecretDatabase _database;

  @override
  Future<Map<String, AdaptiveRateLimitState>> loadAll() async {
    final db = await _database.database;
    final rows = await db.query('provider_rate_limit_state');
    final result = <String, AdaptiveRateLimitState>{};
    for (final row in rows) {
      final provider = row['provider'] as String?;
      final intervalMs = row['interval_ms'] as int?;
      if (provider == null || provider.isEmpty || intervalMs == null || intervalMs <= 0) {
        continue;
      }
      final rawAllowedAt = row['next_allowed_at'] as String?;
      final allowedAt = rawAllowedAt == null
          ? null
          : DateTime.tryParse(rawAllowedAt)?.toUtc();
      result[provider] = AdaptiveRateLimitState(
        interval: Duration(milliseconds: intervalMs),
        pendingAllowedAt: allowedAt,
        blocked: (row['blocked'] as int? ?? 0) == 1,
      );
    }
    return result;
  }

  @override
  Future<void> save(
    String provider,
    AdaptiveRateLimitState state,
  ) async {
    if (provider.trim().isEmpty) {
      throw ArgumentError.value(provider, 'provider', 'Provider must not be empty.');
    }
    final db = await _database.database;
    await db.insert(
      'provider_rate_limit_state',
      {
        'provider': provider,
        'interval_ms': state.interval.inMilliseconds,
        'next_allowed_at': state.pendingAllowedAt?.toUtc().toIso8601String(),
        'blocked': state.blocked ? 1 : 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<String>> listBlockedProviders() async {
    final db = await _database.database;
    final rows = await db.query(
      'provider_rate_limit_state',
      columns: ['provider'],
      where: 'blocked = ?',
      whereArgs: [1],
      orderBy: 'provider ASC',
    );
    return rows
        .map((row) => row['provider'] as String)
        .toList(growable: false);
  }

  @override
  Future<void> remove(String provider) async {
    final db = await _database.database;
    await db.delete(
      'provider_rate_limit_state',
      where: 'provider = ?',
      whereArgs: [provider],
    );
  }
}
