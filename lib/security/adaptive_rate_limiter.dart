import 'dart:async';

/// Persisted provider state. [pendingAllowedAt] is UTC and records the earliest
/// next request start that was committed before the previous request began.
class AdaptiveRateLimitState {
  const AdaptiveRateLimitState({
    required this.interval,
    required this.pendingAllowedAt,
    required this.blocked,
  });

  final Duration interval;
  final DateTime? pendingAllowedAt;
  final bool blocked;
}

/// Storage adapter used by the limiter. Production uses the local SQLite
/// implementation; tests may inject an in-memory fake.
abstract interface class AdaptiveRateLimitStateStore {
  Future<Map<String, AdaptiveRateLimitState>> loadAll();
  Future<void> save(String provider, AdaptiveRateLimitState state);
  Future<void> remove(String provider);
}

/// Conservative per-provider pacing. Requests are still issued sequentially
/// by NativeBalanceCheckService; this class never rotates providers or keys.
class AdaptiveRateLimiter {
  factory AdaptiveRateLimiter({
    Duration initialInterval = const Duration(seconds: 1),
    Duration minimumInterval = const Duration(milliseconds: 500),
    Duration maximumInterval = const Duration(seconds: 30),
    Duration successStep = const Duration(milliseconds: 50),
    AdaptiveRateLimitStateStore? stateStore,
  }) =>
      AdaptiveRateLimiter._(
        initialInterval: initialInterval,
        minimumInterval: minimumInterval,
        maximumInterval: maximumInterval,
        successStep: successStep,
        _stateStore: stateStore,
      );

  AdaptiveRateLimiter._({
    required this.initialInterval,
    required this.minimumInterval,
    required this.maximumInterval,
    required this.successStep,
    AdaptiveRateLimitStateStore? stateStore,
  }) : _stateStore = stateStore {
    if (minimumInterval > initialInterval || initialInterval > maximumInterval) {
      throw ArgumentError('Rate limiter intervals are inconsistent.');
    }
  }

  final Duration initialInterval;
  final Duration minimumInterval;
  final Duration maximumInterval;
  final Duration successStep;
  final AdaptiveRateLimitStateStore? _stateStore;
  final Map<String, Duration> _intervals = {};
  final Map<String, DateTime> _nextAllowedAt = {};
  final Set<String> _blockedProviders = {};
  Future<void>? _loadFuture;

  Duration intervalFor(String provider) =>
      _intervals[provider] ?? initialInterval;

  bool isBlocked(String provider) => _blockedProviders.contains(provider);

  /// Load persisted state before checking a provider or sending a request.
  /// Errors are allowed to propagate so a storage failure cannot silently
  /// bypass an existing throttle or access-denied state.
  Future<void> initialize() => _loadFuture ??= _restoreState();

  Future<void> _restoreState() async {
    final store = _stateStore;
    if (store == null) return;
    final saved = await store.loadAll();
    for (final entry in saved.entries) {
      final state = entry.value;
      final boundedInterval = state.interval < minimumInterval
          ? minimumInterval
          : state.interval > maximumInterval
              ? maximumInterval
              : state.interval;
      _intervals[entry.key] = boundedInterval;
      final allowedAt = state.pendingAllowedAt?.toUtc();
      if (allowedAt != null) _nextAllowedAt[entry.key] = allowedAt;
      if (state.blocked) _blockedProviders.add(entry.key);
    }
  }

  Future<void> _persist(String provider) async {
    final store = _stateStore;
    if (store == null) return;
    await store.save(
      provider,
      AdaptiveRateLimitState(
        interval: intervalFor(provider),
        pendingAllowedAt: _nextAllowedAt[provider],
        blocked: isBlocked(provider),
      ),
    );
  }

  Future<void> waitTurn(String provider) async {
    await initialize();
    if (isBlocked(provider)) {
      throw StateError('Provider $provider is blocked pending access review.');
    }
    final now = DateTime.now().toUtc();
    final allowedAt = _nextAllowedAt[provider];
    if (allowedAt != null && allowedAt.isAfter(now)) {
      await Future<void>.delayed(allowedAt.difference(now));
    }
    // Commit the next start before making the request. A process death after
    // this point cannot restart the same provider immediately on relaunch.
    _nextAllowedAt[provider] =
        DateTime.now().toUtc().add(intervalFor(provider));
    await _persist(provider);
  }

  Future<void> recordSuccess(String provider) async {
    await initialize();
    final current = intervalFor(provider);
    final next = current - successStep;
    _intervals[provider] = next < minimumInterval ? minimumInterval : next;
    await _persist(provider);
  }

  Future<void> recordFailure(
    String provider, {
    bool throttled = false,
    Duration? retryAfter,
  }) async {
    await initialize();
    final current = intervalFor(provider);
    final doubled = current * 2;
    final next = doubled > maximumInterval ? maximumInterval : doubled;
    _intervals[provider] = next < minimumInterval ? minimumInterval : next;

    // A server-provided Retry-After takes precedence when it is longer than
    // the adaptive backoff. Ordinary failures also increase the delay.
    final delay = retryAfter != null && retryAfter > next ? retryAfter : next;
    final retryAt = DateTime.now().toUtc().add(delay);
    final existing = _nextAllowedAt[provider];
    if (existing == null || retryAt.isAfter(existing)) {
      _nextAllowedAt[provider] = retryAt;
    }
    await _persist(provider);
  }

  Future<void> blockProvider(String provider) async {
    await initialize();
    _blockedProviders.add(provider);
    await _persist(provider);
  }

  /// Explicit administrative reset; never called automatically on a 403.
  Future<void> resetProvider(String provider) async {
    await initialize();
    _intervals.remove(provider);
    _nextAllowedAt.remove(provider);
    _blockedProviders.remove(provider);
    await _stateStore?.remove(provider);
  }
}
