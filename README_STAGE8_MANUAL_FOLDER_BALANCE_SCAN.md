# Stage 8 — Manual folder balance scan

## User workflow

- Open the **Balance Check** tab.
- Select one numbered phrase folder manually.
- Start, pause, or resume the scan for that folder.
- Other folders are not included unless selected separately.
- A completed folder can be checked again from its first phrase after confirmation.

## Rate control

Phrase records are processed sequentially. The scan persists the next permitted start time before decrypting a phrase and enforces a minimum 15-second interval between phrase starts (at most four phrase starts per minute). A phrase is fully processed before the next phrase begins. Address requests within a phrase are also sequential in the current balance service, so there is no overlapping phrase scan.

This is an application-side pace limit, not a guarantee that a public provider will never rate-limit the device IP. Provider-specific quotas and outages can still produce an unknown result.

## Resume and persistence

- The last completed stable phrase number is stored per folder.
- Public address and balance results are stored locally per phrase/address. Mnemonics, seeds and private keys are not stored in the scan-results tables.
- Closing or backgrounding the app requests a pause after the current phrase; after reopening, the user must manually select the folder and resume. If Android terminates the process during a phrase, that phrase is retried on resume.
- The saved next-allowed-start timestamp prevents a fast restart from exceeding the 15-second interval.
- Deleting a phrase also deletes its saved balance rows; phrase numbering remains stable.
- Choosing a full recheck resets that folder's cursor and deletes its old result rows before requesting all addresses again.
- A phrase advances the folder cursor only after every expected address has a saved terminal provider response. `complete` is a valid balance response; `accountNotFound` is retained as a distinct non-zero-confirming status; `failed`, missing, or unknown result statuses keep the phrase pending.
- When resuming, successful and `accountNotFound` address results are reused; only failed or missing address lookups are requested again. A full folder recheck remains available when the user wants to refresh every address.
- When loading an older Stage 8 scan, the repository rewinds the saved cursor to the earliest phrase with a persisted failed/unknown result so it is not silently skipped.

## Scope limitations

The scanner uses the address derivation currently implemented in `WalletAddressDerivationService` and the network/asset coverage currently implemented in `NativeBalanceCheckService`. It does not discover arbitrary token contracts, scan all derivation indexes, scan change branches, or claim full-wallet coverage. An unavailable or incomplete provider response remains unknown and is not treated as a confirmed zero balance.

## Verification status

Repository tests cover manual/persisted folder scan state, the saved 15-second interval, per-address callback sequencing, partial-result persistence, refusal to advance on failed/missing results, legacy-cursor repair, full-folder reset, and result cleanup after phrase deletion. Flutter/Dart SDK execution and an Android build must still be run in CI/Codemagic; this source update has not been represented as a successful Flutter test run or APK build.
