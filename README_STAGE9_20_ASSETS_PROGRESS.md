# Stage 9 — 20-Asset Registry, EVM Tokens, and Adaptive Provider Pacing

## Scope of this source update

This update begins the approved 20-asset expansion. It does **not** claim that all
20 symbols or all 24 planned network/asset combinations are fully implemented.
The application explicitly reports the currently enabled coverage and leaves
unverified derivation/provider combinations out of the scan queue.

## Implemented in this update

- Added `lib/security/network_registry.dart` as the canonical registry for the
  approved 20 symbols and 24 network/asset combinations.
- Added stable network IDs, asset IDs, contract-aware token identities, and
  derivation-profile identity to `DerivedWalletAddress`.
- Added Ethereum ERC-20 derivation rows for USDC, DAI, LINK, LEO, and WBT using
  the already validated EVM address path.
- Added HYPE native balance lookup on HyperEVM using its own RPC endpoint and
  expected chain ID 999.
- Generalized Ethereum token checking to validate the registered contract,
  confirm contract bytecode exists, call `balanceOf`, and check the registered
  precision. Ethereum WBT is configured at 8 decimals; LEO/LINK/DAI at 18;
  USDT/USDC at 6. The on-chain `decimals()` response must match this registry.
- Added a conservative per-provider adaptive rate limiter at the actual HTTP/RPC
  request layer (not merely once per asset). Requests remain sequential;
  success slowly reduces the interval, failures increase it,
  HTTP 429 honors `Retry-After`, and HTTP 403 blocks that provider for the
  lifetime of the service instance.
- Upgraded the local database schema to version 5. Existing scan rows are
  retained and backfilled with stable network, asset, and derivation-profile
  identities. The result unique index now includes the contract-aware asset
  and derivation identity.
- Updated resume matching so an already completed token/network/path result is
  reused only when its full identity matches. The v4-to-v5 migration was also
  checked against SQLite for preservation of existing rows and exact derivation
  profile reconstruction.
- Added UI coverage disclosure. The current registry has 11 enabled symbols
  across 12 enabled network/asset instances; the remaining combinations are
  deliberately withheld until their derivation and provider adapters pass tests.
- Added MockClient test cases for all six Ethereum ERC-20 contracts, HyperEVM
  chain validation, HTTP 403 stop behavior, and HTTP 429 Retry-After handling.

## Not yet enabled

The following target symbols still need their own derivation and provider
implementation before the scan is allowed to query them:

- XRP, SOL, ZEC, DOGE, ADA, XLM, BCH, LTC, and NEAR.
- USDT and USDC on Solana.
- HYPE on HyperCore Spot.

The current ZEC scope is still intended to be transparent-address-only; shielded
balance discovery is not claimed. ADA needs a Cardano-compatible derivation
implementation; it must not be treated as generic SLIP-0010 Ed25519.

## Dependencies

No new runtime package was added in this stage. The current HTTP, cryptography,
BIP-39, and wallet-core dependencies are reused. A Cardano-specific dependency
will only be added after a separate Android/Codemagic prototype is verified
against official vectors.

## Verification status

- Source files and tests were updated.
- The v4-to-v5 identity migration SQL was exercised independently with Python
  SQLite, including a check that a saved `m/44'/60'/0'/0/0` path maps to the
  same `m/44'/60'/0'` profile used by the Dart identity getter.
- `flutter analyze`, `flutter test`, and Android build were **not run** in this
  environment because neither Flutter nor Dart is installed and external SDK
  download is unavailable. The added Dart tests remain unexecuted until Codemagic.
- This ZIP is a source-change candidate, not a verified APK and not a release
  certification. Run the full checks in Codemagic before replacing the GitHub
  source or installing a build.

## Security notes

- Mnemonics, seeds, and private keys are not passed to balance providers.
- No arbitrary token contracts are queried; Ethereum token contracts must
  match this registry.
- A malformed provider response, missing contract code, wrong chain ID,
  missing account, or HTTP error must not become a confirmed zero balance.
- The existing `crypto_wallet_core 0.1.0` dependency remains unaudited. This
  update does not certify the app for storing or managing real funds.

## Stage 9.1 — Android background scan

See `README_STAGE9_1_ANDROID_FOREGROUND_SCAN.md` for the native Android foreground service, retained Flutter engine, ongoing progress notification, notification pause action, wake-lock behavior, Android 15 service-timeout limit, and the required physical-device test matrix. This addition does not add a Flutter runtime dependency.


## Stage 9.2 — Corrective follow-up

The scan-run schema is now version 6. Each folder stores a deterministic scan-plan
marker derived from the active registry and a manually maintained derivation-plan
revision. When the active address plan changes, only the cursor is rewound; previously
saved results are retained. During resume, the repository skips matching final results
and retries missing/failed/unknown identities for the active plan. Historical failures
for retired assets no longer rewind the current cursor or block completion of the current
plan. See
`README_STAGE9_2_CORRECTIONS.md` for the engine startup fix and test/verification limits.

## Stage 9.2.1 override

The v5 schema and process-lifetime-only provider pacing described above are the
historical Stage 9 baseline. Stage 9.2.1 advances the schema to v7, persists
per-provider interval/Retry-After/403 state, splits confirmed and mempool BTC
amounts, and canonicalises the currently supported derivation-profile IDs. See
`README_STAGE9_2_1_CORRECTIONS.md` for the current behavior.
