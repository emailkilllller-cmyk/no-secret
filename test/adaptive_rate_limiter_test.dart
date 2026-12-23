import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/security/adaptive_rate_limiter.dart';

class MemoryRateLimitStore implements AdaptiveRateLimitStateStore {
  final Map<String, AdaptiveRateLimitState> values = {};

  @override
  Future<Map<String, AdaptiveRateLimitState>> loadAll() async =>
      Map<String, AdaptiveRateLimitState>.from(values);

  @override
  Future<void> save(String provider, AdaptiveRateLimitState state) async {
    values[provider] = state;
  }

  @override
  Future<void> remove(String provider) async {
    values.remove(provider);
  }
}

void main() {
  group('AdaptiveRateLimiter', () {
    test('starts conservatively and reduces interval only after successes', () async {
      final limiter = AdaptiveRateLimiter(
        initialInterval: const Duration(milliseconds: 600),
        minimumInterval: const Duration(milliseconds: 200),
        maximumInterval: const Duration(seconds: 4),
        successStep: const Duration(milliseconds: 100),
      );

      expect(limiter.intervalFor('provider-a'),
          const Duration(milliseconds: 600));
      await limiter.recordSuccess('provider-a');
      expect(limiter.intervalFor('provider-a'),
          const Duration(milliseconds: 500));
      await limiter.recordSuccess('provider-a');
      expect(limiter.intervalFor('provider-a'),
          const Duration(milliseconds: 400));
    });

    test('increases delay after failure and respects retry-after', () async {
      final limiter = AdaptiveRateLimiter(
        initialInterval: const Duration(milliseconds: 500),
        minimumInterval: const Duration(milliseconds: 250),
        maximumInterval: const Duration(seconds: 8),
        successStep: const Duration(milliseconds: 50),
      );

      await limiter.recordFailure('provider-a');
      expect(limiter.intervalFor('provider-a'), const Duration(seconds: 1));
      await limiter.recordFailure(
        'provider-a',
        throttled: true,
        retryAfter: const Duration(seconds: 10),
      );
      expect(limiter.intervalFor('provider-a'), const Duration(seconds: 2));
    });

    test('keeps providers isolated', () async {
      final limiter = AdaptiveRateLimiter();
      await limiter.recordFailure('provider-a');
      expect(limiter.intervalFor('provider-a'), const Duration(seconds: 2));
      expect(limiter.intervalFor('provider-b'), const Duration(seconds: 1));
    });

    test('persists delay and 403 block, and restores them in a new instance', () async {
      final store = MemoryRateLimitStore();
      final first = AdaptiveRateLimiter(stateStore: store);
      await first.recordFailure(
        'provider-a',
        throttled: true,
        retryAfter: const Duration(seconds: 12),
      );
      await first.blockProvider('provider-a');
      expect(store.values['provider-a']!.blocked, isTrue);
      expect(store.values['provider-a']!.pendingAllowedAt, isNotNull);

      final relaunched = AdaptiveRateLimiter(stateStore: store);
      await relaunched.initialize();
      expect(relaunched.isBlocked('provider-a'), isTrue);
      expect(relaunched.intervalFor('provider-a'), const Duration(seconds: 2));

      await relaunched.resetProvider('provider-a');
      expect(relaunched.isBlocked('provider-a'), isFalse);
      expect(store.values, isEmpty);
    });

    test('rejects an inconsistent interval configuration', () {
      expect(
        () => AdaptiveRateLimiter(
          initialInterval: const Duration(milliseconds: 100),
          minimumInterval: const Duration(milliseconds: 200),
        ),
        throwsArgumentError,
      );
    });
  });
}
