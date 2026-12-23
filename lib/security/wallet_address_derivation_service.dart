import 'dart:typed_data';

import 'package:crypto_wallet_core/crypto_wallet_core.dart' as core;

import 'network_registry.dart';

/// Public address data only. This model deliberately has no private-key,
/// seed, mnemonic, or extended-private-key fields.
class DerivedWalletAddress {
  const DerivedWalletAddress({
    required this.network,
    required this.asset,
    required this.addressType,
    required this.derivationPath,
    required this.address,
    this.tokenContractAddress,
    this.queryAddressHex,
    this.networkId,
    this.assetId,
    this.derivationProfile,
  });

  final String network;
  final String asset;
  final String addressType;
  final String derivationPath;
  final String address;

  /// Official token contract, present only for token rows such as USDT.
  final String? tokenContractAddress;

  /// Public 20-byte address payload used by contract balanceOf(address) calls.
  /// This is hex without a 0x prefix and contains no private material.
  final String? queryAddressHex;

  /// Stable chain identity, separate from its UI display name.
  final String? networkId;

  /// Stable asset identity. For tokens this must include the contract/Mint.
  final String? assetId;

  /// Named derivation profile for audit and result de-duplication.
  final String? derivationProfile;

  String get stableNetworkId => networkId ?? switch (network) {
        'Bitcoin' => 'bip122:000000000019d6689c085ae165831e93',
        'Ethereum' => 'eip155:1',
        'BNB Smart Chain' => 'eip155:56',
        'TRON' => 'tron:mainnet',
        'HyperEVM' => 'eip155:999',
        'HyperCore' => 'hyperliquid:core',
        'Solana' => 'solana:mainnet',
        'XRP Ledger' => 'xrpl:mainnet',
        'Zcash' => 'zcash:mainnet',
        'Dogecoin' => 'doge:mainnet',
        'Bitcoin Cash' => 'bch:mainnet',
        'Litecoin' => 'ltc:mainnet',
        'Cardano' => 'cardano:mainnet',
        'Stellar' => 'stellar:public',
        'NEAR' => 'near:mainnet',
        _ => 'unknown:${network.toLowerCase().replaceAll(' ', '-')}',
      };

  String get stableAssetId {
    final contract = tokenContractAddress;
    if (contract == null) return assetId ?? 'native:$asset';
    // EVM contract addresses are case-insensitive; Base58 identifiers such as
    // TRON and Solana mints are case-sensitive and must retain their casing.
    final normalizedContract = network == 'Ethereum'
        ? contract.toLowerCase()
        : contract;
    return assetId ?? 'token:$normalizedContract';
  }

  String get stableDerivationProfile {
    final explicit = derivationProfile;
    if (explicit != null && explicit.isNotEmpty) return explicit;

    final bitcoin = RegExp(r"^m/(44|49|84)'/0'/[0-9]+'/0/[0-9]+$")
        .firstMatch(derivationPath);
    if (network == 'Bitcoin' && bitcoin != null) {
      return 'BIP${bitcoin.group(1)}-0';
    }
    if ((network == 'Ethereum' ||
            network == 'BNB Smart Chain' ||
            network == 'HyperEVM') &&
        RegExp(r"^m/44'/60'/[0-9]+'/0/[0-9]+$")
            .hasMatch(derivationPath)) {
      return 'BIP44-60';
    }
    if (network == 'TRON' &&
        RegExp(r"^m/44'/195'/[0-9]+'/0/[0-9]+$")
            .hasMatch(derivationPath)) {
      return 'BIP44-195';
    }
    // Do not truncate an unknown path into a potentially colliding profile.
    return 'legacy-path:$derivationPath';
  }

  String get stableIdentity =>
      '$stableNetworkId|$stableAssetId|$stableDerivationProfile|$derivationPath|$address';
}

/// Local-only BIP-39/BIP-32 address derivation for the first receive address.
///
/// Supported in this stage:
/// - Bitcoin BIP-44 legacy, BIP-49 nested SegWit, BIP-84 native SegWit.
/// - Ethereum and BNB Smart Chain (same EVM key/address path).
/// - Official Tether USDt on Ethereum (ERC-20) and TRON (TRC-20).
/// - TRON using BIP-44 coin type 195 and TRON Base58Check encoding.
///
/// BNB Smart Chain is intentionally not assigned an official Tether USDt
/// contract here. Tether's current supported-protocol page lists XAUt (not
/// USDt) under its BNB Smart Chain contract section. A third-party/pegged
/// BSC token must not be labelled as official Tether USDt.
///
/// This is an experimental derivation adapter, not a production security
/// certification. crypto_wallet_core 0.1.0 explicitly states that it has not
/// undergone an independent security audit and has no constant-time
/// guarantees. Do not use this build to protect real funds until the chosen
/// cryptographic implementation receives independent security review.
class WalletAddressDerivationService {
  const WalletAddressDerivationService();

  static const int _maxNonHardenedIndex = 0x7fffffff;
  static const String ethereumUsdtContract =
      '0xdAC17F958D2ee523a2206206994597C13D831ec7';
  static const String tronUsdtContract =
      'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t';
  static const String ethereumUsdcContract = NetworkRegistry.ethereumUsdc;
  static const String ethereumDaiContract = NetworkRegistry.ethereumDai;
  static const String ethereumLinkContract = NetworkRegistry.ethereumLink;
  static const String ethereumLeoContract = NetworkRegistry.ethereumLeo;
  static const String ethereumWbtContract = NetworkRegistry.ethereumWbt;

  List<DerivedWalletAddress> deriveFirstReceiveAddresses(
    String mnemonic, {
    String passphrase = '',
    int accountIndex = 0,
    int addressIndex = 0,
  }) {
    _validateIndex(accountIndex, 'accountIndex');
    _validateIndex(addressIndex, 'addressIndex');

    final normalizedMnemonic = mnemonic.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (!core.Bip39.validateMnemonic(normalizedMnemonic)) {
      throw const FormatException('عبارت بازیابی معتبر BIP-39 نیست.');
    }
    // crypto_wallet_core 0.1.0 requires NFKD-normalised non-ASCII text and
    // does not bundle a Unicode normaliser. This app currently supplies an
    // empty passphrase; reject non-ASCII passphrases rather than deriving a
    // potentially different wallet silently.
    if (!passphrase.codeUnits.every((unit) => unit <= 0x7f)) {
      throw const FormatException(
        'در این نسخه فقط Passphrase خالی یا کاراکترهای ASCII پشتیبانی می‌شود.',
      );
    }

    Uint8List? seed;
    final results = <DerivedWalletAddress>[];
    try {
      seed = core.Bip39.mnemonicToSeed(
        normalizedMnemonic,
        passphrase: passphrase,
      );
      final root = core.HDKey.fromSeed(seed);

      // Bitcoin: derive hardened account nodes privately, then derive the
      // external chain and address index from the public-only account key.
      final btcSpecs = <({int purpose, String label})>[
        (purpose: 44, label: 'Legacy (P2PKH)'),
        (purpose: 49, label: 'Nested SegWit (P2SH-P2WPKH)'),
        (purpose: 84, label: 'Native SegWit (P2WPKH)'),
      ];
      for (final spec in btcSpecs) {
        final path = "m/${spec.purpose}'/0'/$accountIndex'/0/$addressIndex";
        final account = root
            .derivePath("m/${spec.purpose}'/0'/$accountIndex'")
            .neuter();
        final publicKey = account.derivePath('0/$addressIndex').publicKey;
        final address = switch (spec.purpose) {
          44 => core.BitcoinAddress.p2pkh(publicKey),
          49 => core.BitcoinAddress.p2shP2wpkh(publicKey),
          84 => core.BitcoinAddress.p2wpkh(publicKey),
          _ => throw StateError('Unsupported Bitcoin address purpose.'),
        };
        results.add(DerivedWalletAddress(
          network: 'Bitcoin',
          asset: 'BTC',
          addressType: spec.label,
          derivationPath: path,
          address: address,
          derivationProfile: 'BIP${spec.purpose}-0',
        ));
      }

      // EVM: Ethereum and BNB Smart Chain use the same coin type 60 path.
      // An ERC-20 token uses the same wallet address as the native asset;
      // the token contract is a separate identifier, not a second wallet.
      final evmPath = "m/44'/60'/$accountIndex'/0/$addressIndex";
      final evmKey = root.derivePath(evmPath).privateKey;
      if (evmKey == null) throw StateError('EVM child private key unavailable.');
      try {
        final evmAddress = core.EthereumAddress.fromPrivateKey(evmKey);
        final evmAddressHex = evmAddress.substring(2).toLowerCase();
        results.add(DerivedWalletAddress(
          network: 'Ethereum',
          asset: 'ETH',
          addressType: 'EVM (EIP-55)',
          derivationPath: evmPath,
          address: evmAddress,
          derivationProfile: 'BIP44-60',
        ));
        results.add(DerivedWalletAddress(
          network: 'Ethereum',
          asset: 'USDT',
          addressType: 'ERC-20 · Tether USDt',
          derivationPath: evmPath,
          address: evmAddress,
          derivationProfile: 'BIP44-60',
          tokenContractAddress: ethereumUsdtContract,
          queryAddressHex: evmAddressHex,
        ));
        results.add(DerivedWalletAddress(
          network: 'BNB Smart Chain',
          asset: 'BNB',
          addressType: 'EVM (همان آدرس اتریوم)',
          derivationPath: evmPath,
          address: evmAddress,
          derivationProfile: 'BIP44-60',
        ));

        // Ethereum tokens reuse the same public EVM address. Each contract
        // is stored as a distinct asset identity and checked independently.
        const ethereumTokens = <({String symbol, String contract, String label})>[
          (symbol: 'USDC', contract: ethereumUsdcContract, label: 'USD Coin'),
          (symbol: 'DAI', contract: ethereumDaiContract, label: 'Dai'),
          (symbol: 'LINK', contract: ethereumLinkContract, label: 'Chainlink'),
          (symbol: 'LEO', contract: ethereumLeoContract, label: 'UNUS SED LEO'),
          (symbol: 'WBT', contract: ethereumWbtContract, label: 'WhiteBIT Coin'),
        ];
        for (final token in ethereumTokens) {
          results.add(DerivedWalletAddress(
            network: 'Ethereum',
            asset: token.symbol,
            addressType: 'ERC-20 · ${token.label}',
            derivationPath: evmPath,
            address: evmAddress,
            derivationProfile: 'BIP44-60',
            tokenContractAddress: token.contract,
            queryAddressHex: evmAddressHex,
          ));
        }
        results.add(DerivedWalletAddress(
          network: 'HyperEVM',
          asset: 'HYPE',
          addressType: 'EVM native · HyperEVM',
          derivationPath: evmPath,
          address: evmAddress,
          derivationProfile: 'BIP44-60',
        ));
      } finally {
        evmKey.fillRange(0, evmKey.length, 0);
      }

      // TRON: BIP-44 coin type 195; public key is uncompressed, then Keccak-256
      // is applied to X||Y, followed by 0x41 and Base58Check.
      final tronPath = "m/44'/195'/$accountIndex'/0/$addressIndex";
      final tronKey = root.derivePath(tronPath).privateKey;
      if (tronKey == null) throw StateError('TRON child private key unavailable.');
      try {
        final uncompressedPublicKey = core.Secp256k1.publicKeyFromPrivate(
          tronKey,
          compressed: false,
        );
        if (uncompressedPublicKey.length != 65 || uncompressedPublicKey.first != 4) {
          throw StateError('Unexpected uncompressed secp256k1 public-key format.');
        }
        final digest = core.keccak256(uncompressedPublicKey.sublist(1));
        final addressPayload = digest.sublist(digest.length - 20);
        final tronPayload = <int>[0x41, ...addressPayload];
        final tronAddress = core.Base58.encodeCheck(tronPayload);
        if (!tronAddress.startsWith('T')) {
          throw StateError('Derived TRON address has an unexpected prefix.');
        }
        final tronAddressHex = addressPayload
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join();
        results.add(DerivedWalletAddress(
          network: 'TRON',
          asset: 'TRX',
          addressType: 'Base58Check',
          derivationPath: tronPath,
          address: tronAddress,
          derivationProfile: 'BIP44-195',
        ));
        results.add(DerivedWalletAddress(
          network: 'TRON',
          asset: 'USDT',
          addressType: 'TRC-20 · Tether USDt',
          derivationPath: tronPath,
          address: tronAddress,
          derivationProfile: 'BIP44-195',
          tokenContractAddress: tronUsdtContract,
          queryAddressHex: tronAddressHex,
        ));
      } finally {
        tronKey.fillRange(0, tronKey.length, 0);
      }

      return List.unmodifiable(results);
    } finally {
      // Best-effort clearing of the copied seed buffer. Dart cannot guarantee
      // zeroisation of all internal key objects or garbage-collected copies.
      final seedToClear = seed;
      if (seedToClear != null) {
        seedToClear.fillRange(0, seedToClear.length, 0);
      }
    }
  }

  void _validateIndex(int value, String name) {
    if (value < 0 || value > _maxNonHardenedIndex) {
      throw RangeError.range(value, 0, _maxNonHardenedIndex, name);
    }
  }
}
