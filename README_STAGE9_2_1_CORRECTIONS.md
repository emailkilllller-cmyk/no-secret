# Stage 9.2.1 — Persistent Provider State, Bitcoin Balance Split, and Stable Profiles

## 1. Persistent provider pacing

`AdaptiveRateLimiter` now accepts an `AdaptiveRateLimitStateStore`. The production
scan page injects `ProviderRateLimitRepository`, which persists one row per provider:

- current adaptive interval;
- next allowed request timestamp in UTC;
- whether the provider is blocked after HTTP 403;
- state update timestamp.

The limiter restores this state before the first request. It saves the next request
start time before issuing the HTTP call, persists a longer server `Retry-After`, and
persists the blocked state after 403. A 403 remains blocked across app restarts until
an explicit reset is performed after checking the provider's access configuration.
No alternate-provider rotation, proxy use, or API-key rotation is added.

If the local state store cannot be read or written, the limiter fails closed rather
than intentionally bypassing a persisted throttle state. The existing sequential
single-request behavior remains unchanged.

## 2. Bitcoin confirmed and mempool amounts

The Bitcoin adapter now returns three related values:

- `confirmedAtomicAmount`: confirmed UTXO balance (`chain_stats` funded minus spent);
- `pendingAtomicAmount`: net mempool delta (`mempool_stats` funded minus spent);
- `atomicAmount`: combined amount retained for compatibility with prior summaries.

The mempool delta is allowed to be negative because an unconfirmed spend can spend
confirmed UTXOs. Confirmed balance and the combined total must remain non-negative.
The scan-result table stores the two separate values, and the result UI displays
confirmed balance, mempool delta, and combined amount distinctly. Older rows keep
null in the new columns and continue to display their previously stored total.

## 3. Canonical derivation-profile identity

Derived receive addresses now carry stable profile IDs:

- Bitcoin BIP-44 / BIP-49 / BIP-84 paths: `BIP44-0`, `BIP49-0`, `BIP84-0`;
- Ethereum, BNB Smart Chain, and HyperEVM: `BIP44-60`;
- TRON: `BIP44-195`.

The fallback for unknown paths retains the full path in a `legacy-path:` identity; it
no longer truncates the path into a misleading profile value. The scan-plan revision
is advanced so every folder reconciles the new identity scheme on its next explicit
resume.

Schema v7 migrates known old path prefixes to canonical IDs. Unknown profiles are
left unchanged. If multiple historical rows would collapse onto the same unique
identity, one row is selected for canonical reuse (preferring an already-canonical
row and then a final successful result); the other historical rows are retained
under unique `legacy-duplicate:` IDs rather than deleted or overwritten.

## 4. Tests added or updated

- provider throttle and 403 state survive a SQLite close/reopen;
- explicit provider reset removes the persisted state;
- HTTP retry delay is persisted and restored;
- Bitcoin confirmed amount, pending delta, and combined amount are asserted;
- a negative mempool delta is tested independently of confirmed balance;
- actual derived Bitcoin/EVM/TRON addresses expose canonical profile IDs;
- the v4-to-v7 migration checks retained old results, canonical profile IDs, and
  the new columns/table.

## Verification status and limitations

The source patch is not yet approved for integration. Python/XML/Bash and independent
SQLite checks can be performed during patch review. Flutter Analyze/Test and Gradle
APK/AAB builds must run in Codemagic. Background-service and database-reopen behavior
must also be exercised on a physical Android device. This patch does not certify the
cryptographic dependency for real-fund use.
