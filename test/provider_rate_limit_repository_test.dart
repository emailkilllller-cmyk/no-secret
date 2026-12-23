import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/data/no_secret_database.dart';
import 'package:no_secret/data/provider_rate_limit_repository.dart';
import 'package:no_secret/security/adaptive_rate_limiter.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('provider delay and access-denied state survive database reopen', () async {
    final directory = await Directory.systemTemp.createTemp('ns_provider_state_');
    final path = p.join(directory.path, 'provider_state.db');
    NoSecretDatabase? firstDatabase;
    NoSecretDatabase? reopenedDatabase;
    try {
      firstDatabase = NoSecretDatabase.forTesting(databasePath: path);
      final firstRepository = ProviderRateLimitRepository(database: firstDatabase);
      final firstLimiter = AdaptiveRateLimiter(stateStore: firstRepository);
      await firstLimiter.recordFailure(
        'mempool.space',
        throttled: true,
        retryAfter: const Duration(seconds: 17),
      );
      await firstLimiter.blockProvider('mempool.space');
      await firstDatabase.close();
      firstDatabase = null;

      reopenedDatabase = NoSecretDatabase.forTesting(databasePath: path);
      final reopenedRepository =
          ProviderRateLimitRepository(database: reopenedDatabase);
      final reopenedLimiter = AdaptiveRateLimiter(stateStore: reopenedRepository);
      await reopenedLimiter.initialize();
      expect(reopenedLimiter.isBlocked('mempool.space'), isTrue);
      expect(reopenedLimiter.intervalFor('mempool.space'), const Duration(seconds: 2));

      final state = (await reopenedRepository.loadAll())['mempool.space'];
      expect(state, isNotNull);
      expect(state!.pendingAllowedAt, isNotNull);
      expect(state.blocked, isTrue);
      expect(await reopenedRepository.listBlockedProviders(), ['mempool.space']);

      await reopenedLimiter.resetProvider('mempool.space');
      expect(await reopenedRepository.loadAll(), isEmpty);
      expect(await reopenedRepository.listBlockedProviders(), isEmpty);
    } finally {
      await firstDatabase?.close();
      await reopenedDatabase?.close();
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  });
}
