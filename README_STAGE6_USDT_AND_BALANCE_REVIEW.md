# Stage 6 — Official USDT address rows and manual balance checks

This stage builds on Stage 5 and keeps the wallet phrase, seed, and private keys on-device.
Only public wallet addresses and read-only contract query data are sent to network providers.

## USDT receiving address vs token contract

USDT does not create a separate wallet address. The receiving address is the same public
address derived for the wallet on that network. The token contract address is a separate
identifier for the token and must never be shown as the user's deposit destination.

| Network | Token standard | Official Tether USDt contract | Wallet address used |
|---|---|---|---|
| Ethereum | ERC-20 | `0xdAC17F958D2ee523a2206206994597C13D831ec7` | Same EVM address as ETH |
| TRON | TRC-20 | `TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t` | Same TRON address as TRX |

The contract addresses above are listed on Tether's current supported-protocol page. The page's
BNB Smart Chain section currently lists the XAUt contract, not a USDt contract. This stage therefore
does not label third-party or Binance-pegged BSC tokens as official Tether USDt. Do not send USDT
using a network/token combination that the receiving service does not explicitly support.

## Balance query behavior

- Ethereum native ETH: `eth_chainId` is checked for chain ID `1`, then `eth_getBalance` is queried.
- BNB Smart Chain native BNB: `eth_chainId` is checked for chain ID `56`, then `eth_getBalance` is queried.
- Ethereum USDT: chain ID `1` is checked, then read-only `eth_call` invokes `balanceOf(address)` on the official Tether contract and `decimals()` is read. The reported decimal precision must be `6`.
- TRON native TRX: `wallet/getaccount` is used. An empty object is reported as account not found, not as a confirmed zero balance; an existing account that omits `balance` may be reported as zero per the official API semantics.
- TRON USDT: read-only `wallet/triggerconstantcontract` calls `balanceOf(address)` and `decimals()` on the official TRC-20 Tether contract. The reported decimal precision must be `6`.
- Bitcoin native BTC: confirmed chain statistics and mempool net amounts are combined from the mempool.space address endpoint.

All checks are manually initiated and read-only. No transfer, signing, or transaction broadcast method is included.

## TRON API key requirement

TronGrid's production Mainnet API requires a `TRON-PRO-API-KEY` header for reliable production access.
The code accepts the key as `--dart-define=TRONGRID_API_KEY=...` or by constructor injection in tests.
Without a key, TRX and TRC-20 USDT checks fail closed and show an unknown result rather than zero.

Codemagic setup:
1. Add a protected environment variable named `TRONGRID_API_KEY` to the Codemagic workflow.
2. Keep in mind that a key embedded in a mobile APK can be extracted. It is an API quota credential,
   not a wallet key, seed, or signing secret. Apply provider quotas/restrictions and rotate it when
   needed. A backend proxy is preferable for a production app if provider policy and budget permit.
3. Build using `flutter build apk --release --dart-define=TRONGRID_API_KEY=$TRONGRID_API_KEY`.

Do not send this key, any wallet phrase, seed, or private key in chat.

## Stage 6 code-review corrections

- Result display matching now uses network + asset + address. This avoids collisions because ETH and
  USDT share one Ethereum wallet address, and TRX and USDT share one TRON wallet address.
- EVM native balance calls now validate the RPC chain ID before accepting a balance result.
- TronGrid requests now include an API key; missing key is a clear failed/unknown state.
- USDT balances are read via the token's contract `balanceOf`, not inferred from native ETH/TRX balances.
- The token's `decimals()` is queried and checked against the official Tether precision of 6 before
  formatting the amount.
- Token contract address is displayed separately from the user's public receiving address.
- BSC-pegged tokens are not mislabelled as official Tether USDt.

## Tests added or expanded

- Ethereum and TRON USDT rows reuse the correct public wallet address and derivation path.
- Ethereum USDT calls `eth_chainId`, `balanceOf(address)`, and `decimals()` with the official contract.
- Wrong EVM chain ID does not produce a balance.
- TRON USDT calls `balanceOf(address)` and `decimals()` through the documented read-only constant-call API. It requires a successful node request and a non-empty `transaction.ret` execution record. The documented default-success record `[{}]` and enum `SUCESS` are accepted; explicit `FAILED`, non-`SUCCESS` `contractRet`, malformed or missing execution records are treated as unknown.
- TRON requests require the API key header; missing key fails closed.
- Existing Bitcoin and native-asset failure/zero handling is retained.

## Important limits

The UI currently tests only account index 0, external receive chain 0, address index 0. It does not scan
all accounts, address indexes, change addresses, Taproot, alternate derivation paths, or other networks.
It is not a full wallet-wide balance report and does not auto-discover all tokens. Only official Tether
USDt on Ethereum and TRON is included in this stage. USD prices, token discovery beyond these two known
contracts, wallet persistence/management, and balance history remain future work.

The local environment used to prepare this patch does not contain Flutter/Dart, so `flutter pub get`,
`flutter analyze`, `flutter test`, and APK build have not been executed here. The unit tests added in this
stage must be run in Codemagic before relying on the result. This experimental crypto derivation package
also remains unaudited; this build is not approved for real funds.
