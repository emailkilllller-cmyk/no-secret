# Stage 5 — Local public-address derivation (experimental)

This stage adds a local address-derivation action to archived generated phrases.
The phrase is decrypted only when the user taps the address icon, is processed
on-device, and is not sent to an API. The UI displays public addresses and
derivation paths only. This stage does not persist wallet metadata or query
blockchain token balances or USD prices.

## Implemented networks and paths

| Network | Standard / path | Output |
|---|---|---|
| Bitcoin legacy | BIP-44 `m/44'/0'/account'/0/index` | P2PKH (`1...`) |
| Bitcoin nested SegWit | BIP-49 `m/49'/0'/account'/0/index` | P2SH-P2WPKH (`3...`) |
| Bitcoin native SegWit | BIP-84 `m/84'/0'/account'/0/index` | P2WPKH (`bc1q...`) |
| Ethereum | BIP-44 `m/44'/60'/account'/0/index` | EIP-55 (`0x...`) |
| BNB Smart Chain | Same EVM path as Ethereum | Same `0x...` address |
| TRON | BIP-44 `m/44'/195'/account'/0/index` | `0x41` + Keccak-256 + Base58Check (`T...`) |

The current UI derives account index `0` and receive address index `0`. The
service API accepts other non-hardened account and address indexes for testing.
A BIP-39 passphrase parameter exists in the service; the current archived-phrase UI
uses the empty passphrase. Because the selected library does not provide Unicode
NFKD normalisation, this stage rejects non-ASCII passphrases rather than silently
deriving a different wallet. Import/restore UI must provide correct BIP-39 NFKD
handling and an explicit passphrase field before external wallets are described
as fully restorable.

## Verification vectors added

- Bitcoin BIP-44, BIP-49 and BIP-84 addresses for the public BIP-39
  `abandon ... about` test vector.
- Ethereum EIP-55 address for the same public test vector.
- TRON address for the public mnemonic example documented by TronWeb.
- Index variation, invalid-checksum rejection and passphrase differentiation.

These are public test phrases only. Never fund addresses derived from public test
mnemonics.

## Manual native-balance checks added in this stage

A user-triggered read-only balance action is included for the six address rows
shown above (the three Bitcoin formats, Ethereum, BNB Smart Chain and TRON).
It queries only native assets: BTC through mempool.space, ETH/BNB through the
PublicNode JSON-RPC endpoints, and TRX through TronGrid's `wallet/getaccount`.
Only public addresses are included in requests. The mnemonic, BIP-39 seed and
private keys are not parameters of the balance service.

A result is marked complete only after a valid provider response. Incomplete
Bitcoin statistics, JSON-RPC errors, HTTP/provider failures and an unrecognised
TRON account are not converted to zero. The official TRON API documents that
an existing account with omitted `balance` can have zero balance, while an
empty object means no account was found; the UI labels the latter as unknown,
not as a confirmed zero.

This is a per-address check for account 0 / receive index 0 only. It does not
scan other address indexes, change branches, alternate account paths, or the
full address gap range. A complete response for one displayed address is not
a complete wallet-wide balance report.

## Explicit limitations

- ERC-20, BEP-20, TRC-10 and TRC-20 token discovery, USD pricing, persistent
  balance history and wallet metadata are not implemented in this stage.
- Bitcoin Taproot (BIP-86), Solana, Litecoin, Dogecoin and other networks are not
  implemented here.
- Wallet address discovery can miss funds if the original wallet used a different
  account, address index, change branch, derivation standard or BIP-39 passphrase.
- The selected `crypto_wallet_core` 0.1.0 package says it has not undergone an
  independent security audit, provides no constant-time guarantees and cannot
  reliably wipe all secret objects from Dart memory. This is a development/test
  integration only; do not use this build to protect real funds. Independent
  cryptographic review or replacement with an audited native implementation is
  required before production use.

## Run on Codemagic / Flutter SDK

```bash
flutter pub get
flutter analyze
flutter test
```

The local environment used to prepare this patch does not contain the Flutter
SDK, so these commands have not been executed here. Build and test this exact
patch in Codemagic before relying on any address output.
