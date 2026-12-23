/// Canonical list of the 20 target assets and the network-specific instances
/// that No Secret intends to inspect. A symbol is not a unique asset identity:
/// tokens on different chains must remain separate records.
enum NetworkSupportState {
  ready,
  derivationPending,
  providerPending,
  limitedCoverage,
}

class NetworkAssetDefinition {
  const NetworkAssetDefinition({
    required this.asset,
    required this.network,
    required this.networkId,
    required this.assetId,
    required this.derivationProfile,
    required this.state,
    this.contractAddress,
    this.decimals,
    this.note,
  });

  final String asset;
  final String network;
  final String networkId;
  final String assetId;
  final String derivationProfile;
  final NetworkSupportState state;
  final String? contractAddress;
  final int? decimals;
  final String? note;

  bool get scanReady => state == NetworkSupportState.ready ||
      state == NetworkSupportState.limitedCoverage;
}

class NetworkRegistry {
  NetworkRegistry._();

  static const String ethereumUsdt =
      '0xdAC17F958D2ee523a2206206994597C13D831ec7';
  static const String ethereumUsdc =
      '0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48';
  static const String ethereumDai =
      '0x6B175474E89094C44Da98b954EedeAC495271d0F';
  static const String ethereumLink =
      '0x514910771AF9Ca656af840dff83E8264EcF986CA';
  static const String ethereumLeo =
      '0x2af5d2ad76741191d15dfe7bf6ac92d4bd912ca3';
  static const String ethereumWbt =
      '0x925206b8a707096ed26ae47c84747fe0bb734f59';
  static const String tronUsdt = 'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t';
  static const String solanaUsdt =
      'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB';
  static const String solanaUsdc =
      'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';

  static const List<NetworkAssetDefinition> definitions = [
    NetworkAssetDefinition(
      asset: 'BTC', network: 'Bitcoin',
      networkId: 'bip122:000000000019d6689c085ae165831e93',
      assetId: 'native:BTC', derivationProfile: 'BIP44-44/49/84-coin0',
      state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'ETH', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'native:ETH', derivationProfile: 'BIP44-60',
      state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'USDT', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0xdac17f958d2ee523a2206206994597c13d831ec7', derivationProfile: 'BIP44-60',
      contractAddress: ethereumUsdt, decimals: 6, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'USDT', network: 'TRON', networkId: 'tron:mainnet',
      assetId: 'token:TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t', derivationProfile: 'BIP44-195',
      contractAddress: tronUsdt, decimals: 6, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'USDT', network: 'Solana', networkId: 'solana:mainnet',
      assetId: 'token:Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB', derivationProfile: 'SLIP10-44-501',
      contractAddress: solanaUsdt, decimals: 6, state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'USDC', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48', derivationProfile: 'BIP44-60',
      contractAddress: ethereumUsdc, decimals: 6, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'USDC', network: 'Solana', networkId: 'solana:mainnet',
      assetId: 'token:EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v', derivationProfile: 'SLIP10-44-501',
      contractAddress: solanaUsdc, decimals: 6, state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'BNB', network: 'BNB Smart Chain', networkId: 'eip155:56',
      assetId: 'native:BNB', derivationProfile: 'BIP44-60',
      state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'XRP', network: 'XRP Ledger', networkId: 'xrpl:mainnet',
      assetId: 'native:XRP', derivationProfile: 'BIP44-144',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'SOL', network: 'Solana', networkId: 'solana:mainnet',
      assetId: 'native:SOL', derivationProfile: 'SLIP10-44-501',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'TRX', network: 'TRON', networkId: 'tron:mainnet',
      assetId: 'native:TRX', derivationProfile: 'BIP44-195',
      state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'HYPE', network: 'HyperCore', networkId: 'hyperliquid:core',
      assetId: 'native:HYPE', derivationProfile: 'BIP44-60',
      state: NetworkSupportState.providerPending,
      note: 'Spot balance uses a separate HyperCore API.',
    ),
    NetworkAssetDefinition(
      asset: 'HYPE', network: 'HyperEVM', networkId: 'eip155:999',
      assetId: 'native:HYPE', derivationProfile: 'BIP44-60',
      state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'ZEC', network: 'Zcash', networkId: 'zcash:mainnet',
      assetId: 'native:ZEC-transparent', derivationProfile: 'BIP44-133',
      state: NetworkSupportState.derivationPending,
      note: 'Transparent addresses only; shielded balances are not covered.',
    ),
    NetworkAssetDefinition(
      asset: 'LEO', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0x2af5d2ad76741191d15dfe7bf6ac92d4bd912ca3', derivationProfile: 'BIP44-60',
      contractAddress: ethereumLeo, decimals: 18, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'DOGE', network: 'Dogecoin', networkId: 'doge:mainnet',
      assetId: 'native:DOGE', derivationProfile: 'BIP44-3',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'LINK', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0x514910771af9ca656af840dff83e8264ecf986ca', derivationProfile: 'BIP44-60',
      contractAddress: ethereumLink, decimals: 18, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'WBT', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0x925206b8a707096ed26ae47c84747fe0bb734f59', derivationProfile: 'BIP44-60',
      contractAddress: ethereumWbt, decimals: 8, state: NetworkSupportState.ready,
    ),
    NetworkAssetDefinition(
      asset: 'ADA', network: 'Cardano', networkId: 'cardano:mainnet',
      assetId: 'native:ADA', derivationProfile: 'CIP1852-Icarus',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'XLM', network: 'Stellar', networkId: 'stellar:public',
      assetId: 'native:XLM', derivationProfile: 'SLIP10-44-148',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'BCH', network: 'Bitcoin Cash', networkId: 'bch:mainnet',
      assetId: 'native:BCH', derivationProfile: 'BIP44-145',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'LTC', network: 'Litecoin', networkId: 'ltc:mainnet',
      assetId: 'native:LTC', derivationProfile: 'BIP44/49/84-2',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'NEAR', network: 'NEAR', networkId: 'near:mainnet',
      assetId: 'native:NEAR', derivationProfile: 'SLIP10-44-397',
      state: NetworkSupportState.derivationPending,
    ),
    NetworkAssetDefinition(
      asset: 'DAI', network: 'Ethereum', networkId: 'eip155:1',
      assetId: 'token:0x6b175474e89094c44da98b954eedeac495271d0f', derivationProfile: 'BIP44-60',
      contractAddress: ethereumDai, decimals: 18, state: NetworkSupportState.ready,
    ),
  ];

  static const Set<String> targetSymbols = {
    'BTC', 'ETH', 'USDT', 'USDC', 'BNB', 'XRP', 'SOL', 'TRX', 'HYPE',
    'ZEC', 'LEO', 'DOGE', 'LINK', 'WBT', 'ADA', 'XLM', 'BCH', 'LTC',
    'NEAR', 'DAI',
  };

  static Set<String> get readySymbols => definitions
      .where((definition) => definition.state == NetworkSupportState.ready)
      .map((definition) => definition.asset)
      .toSet();

  static int get readySymbolCount => readySymbols.length;

  static int get readyNetworkAssetCount => definitions
      .where((definition) => definition.state == NetworkSupportState.ready)
      .length;

  static NetworkAssetDefinition? find({
    required String network,
    required String asset,
    String? contractAddress,
  }) {
    for (final definition in definitions) {
      if (definition.network != network || definition.asset != asset) continue;
      if (contractAddress == null) return definition;
      final registeredContract = definition.contractAddress;
      if (registeredContract == null) continue;
      // EVM addresses are case-insensitive. TRON and Solana use Base58, where
      // letter case changes the identifier and must never be normalized.
      final matches = network == 'Ethereum'
          ? registeredContract.toLowerCase() == contractAddress.toLowerCase()
          : registeredContract == contractAddress;
      if (matches) return definition;
    }
    return null;
  }
}
