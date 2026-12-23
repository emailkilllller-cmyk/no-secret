import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/security/network_registry.dart';

void main() {
  group('NetworkRegistry', () {
    test('contains exactly the approved 20 target symbols', () {
      expect(NetworkRegistry.targetSymbols, hasLength(20));
      expect(NetworkRegistry.targetSymbols,
          containsAll(['BTC', 'ETH', 'USDT', 'USDC', 'BNB', 'XRP', 'SOL',
            'TRX', 'HYPE', 'ZEC', 'LEO', 'DOGE', 'LINK', 'WBT', 'ADA',
            'XLM', 'BCH', 'LTC', 'NEAR', 'DAI']));
      expect(NetworkRegistry.targetSymbols, isNot(contains('XMR')));
      expect(NetworkRegistry.targetSymbols, isNot(contains('USDS')));
      expect(NetworkRegistry.targetSymbols, isNot(contains('USDe')));
      expect(NetworkRegistry.definitions, hasLength(24));
      expect(NetworkRegistry.readySymbolCount, 11);
      expect(NetworkRegistry.readyNetworkAssetCount, 12);
    });

    test('keeps token contracts separate from native assets', () {
      final usdtEth = NetworkRegistry.find(
        network: 'Ethereum',
        asset: 'USDT',
        contractAddress: NetworkRegistry.ethereumUsdt,
      );
      final usdtTron = NetworkRegistry.find(
        network: 'TRON',
        asset: 'USDT',
        contractAddress: NetworkRegistry.tronUsdt,
      );
      expect(usdtEth, isNotNull);
      expect(usdtTron, isNotNull);
      expect(usdtEth!.assetId, isNot(usdtTron!.assetId));
      expect(usdtEth.networkId, isNot(usdtTron.networkId));
    });

    test('preserves case-sensitive Base58 contract and Mint identities', () {
      final usdtTron = NetworkRegistry.find(
        network: 'TRON',
        asset: 'USDT',
        contractAddress: NetworkRegistry.tronUsdt,
      );
      final usdtSolana = NetworkRegistry.find(
        network: 'Solana',
        asset: 'USDT',
        contractAddress: NetworkRegistry.solanaUsdt,
      );
      expect(usdtTron!.assetId, 'token:${NetworkRegistry.tronUsdt}');
      expect(usdtSolana!.assetId, 'token:${NetworkRegistry.solanaUsdt}');
      expect(
        NetworkRegistry.find(
          network: 'TRON',
          asset: 'USDT',
          contractAddress: NetworkRegistry.tronUsdt.toLowerCase(),
        ),
        isNull,
      );
      expect(
        NetworkRegistry.find(
          network: 'Solana',
          asset: 'USDT',
          contractAddress: NetworkRegistry.solanaUsdt.toLowerCase(),
        ),
        isNull,
      );
    });

    test('records token precision per official contract', () {
      expect(
        NetworkRegistry.find(
          network: 'Ethereum',
          asset: 'USDT',
          contractAddress: NetworkRegistry.ethereumUsdt,
        )!.decimals,
        6,
      );
      expect(
        NetworkRegistry.find(
          network: 'Ethereum',
          asset: 'USDC',
          contractAddress: NetworkRegistry.ethereumUsdc,
        )!.decimals,
        6,
      );
      expect(
        NetworkRegistry.find(
          network: 'Ethereum',
          asset: 'DAI',
          contractAddress: NetworkRegistry.ethereumDai,
        )!.decimals,
        18,
      );
      expect(
        NetworkRegistry.find(
          network: 'Ethereum',
          asset: 'WBT',
          contractAddress: NetworkRegistry.ethereumWbt,
        )!.decimals,
        8,
      );
    });

    test('does not mark unimplemented derivation profiles as scan-ready', () {
      final ada = NetworkRegistry.find(network: 'Cardano', asset: 'ADA');
      final sol = NetworkRegistry.find(network: 'Solana', asset: 'SOL');
      final xmr = NetworkRegistry.targetSymbols.contains('XMR');
      expect(ada!.scanReady, isFalse);
      expect(sol!.scanReady, isFalse);
      expect(xmr, isFalse);
    });
  });
}
