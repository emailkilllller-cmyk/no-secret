# Stage 7.1 — Phrase identity, explicit zero-balance display, and follow-up audit

## Changes

- The address/balance sheet now identifies its source phrase by batch number and phrase position. It does not reveal the mnemonic or database record identifier.
- Every derived address card remains visible whether its balance is positive, zero, not found, failed, or not yet checked.
- Before a balance request completes, each address explicitly says: `Not checked; this is not zero`.
- A complete response whose atomic amount is exactly zero is displayed as a confirmed zero for that asset.
- A provider's `accountNotFound` response remains distinct from confirmed zero. This is intentional: a missing account is not treated as proof of a fully checked zero balance.
- The summary distinguishes positive balances, confirmed zero balances, accounts not found, and unknown/failed results.
- The summary is scoped to the currently opened phrase; it is not a combined total across phrases.

## Scope and limitations

- The current derivation/check scope remains the receive address at account 0 / index 0 for supported networks and supported assets.
- This does not scan change branches, later address indexes, or every token.
- The phrase itself is not included in the sheet title or balance result. The displayed batch/phrase position is the association label.
- Runtime Flutter analysis, tests, and Android build must still be executed in Codemagic; no such execution is claimed by this source-only patch.


## Stage 7.1 review correction

- A follow-up source review found that the first Stage 7 patch used the visible row index as the phrase number. Deleting an earlier phrase could therefore relabel later phrases and associate a balance report with the wrong ordinal.
- Schema version 3 adds a persistent `phrase_number` to phrase records and stores the batch/number on fingerprint tombstones. Deleting a phrase therefore does not reuse its number.
- Existing active records are assigned a stable order during migration using `created_at` plus SQLite insertion row order. Existing v2 tombstones created before this migration cannot be assigned their original batch/number because v2 did not store that metadata; their global duplicate-prevention behavior remains intact.
- Added a repository regression test for deletion gaps and non-reused numbering, plus migration assertions. Flutter/Dart runtime tests and Android build still must run in Codemagic.

- The follow-up audit also corrected TRON constant-call response handling: documented `[{}]` default success and `SUCESS` enum are accepted, while explicit `FAILED`, `REVERT`, unknown statuses, malformed entries, and absent execution records are rejected. This matches the current TRON API reference.
