import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/security/wallet_address_derivation_service.dart';

void main() {
  const service = WalletAddressDerivationService();
  const publicBip39Vector =
      'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

  group('WalletAddressDerivationService', () {
    test('derives Bitcoin BIP-44, BIP-49 and BIP-84 public vectors', () {
      final result = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final bitcoin = result.where((item) => item.network == 'Bitcoin').toList();

      expect(result, hasLength(14));
      expect(bitcoin, hasLength(3));
      expect(bitcoin[0].derivationPath, "m/44'/0'/0'/0/0");
      expect(bitcoin[0].address, '1LqBGSKuX5yYUonjxT5qGfpUsXKYYWeabA');
      expect(bitcoin[1].derivationPath, "m/49'/0'/0'/0/0");
      expect(bitcoin[1].address, '37VucYSaXLCAsxYyAPfbSi9eh4iEcbShgf');
      expect(bitcoin[2].derivationPath, "m/84'/0'/0'/0/0");
      expect(bitcoin[2].address, 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu');
      expect(
        bitcoin.map((item) => item.stableDerivationProfile).toList(),
        ['BIP44-0', 'BIP49-0', 'BIP84-0'],
      );
    });

    test('derives checksummed Ethereum and same BSC EVM address', () {
      final result = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final ethereum = result.singleWhere((item) => item.network == 'Ethereum' && item.asset == 'ETH');
      final bsc = result.singleWhere((item) => item.network == 'BNB Smart Chain');

      expect(ethereum.derivationPath, "m/44'/60'/0'/0/0");
      expect(ethereum.address, '0x9858EfFD232B4033E47d90003D41EC34EcaEda94');
      expect(bsc.address, ethereum.address);
      expect(bsc.derivationPath, ethereum.derivationPath);
      expect(ethereum.stableDerivationProfile, 'BIP44-60');
      expect(bsc.stableDerivationProfile, 'BIP44-60');
    });

    test('derives TRON using coin type 195 and Base58Check', () {
      // Public example phrase and address documented by TronWeb.
      const tronMnemonic =
          'patch left empty genuine rain normal syrup yellow consider moon stock denial';
      final result = service.deriveFirstReceiveAddresses(tronMnemonic);
      final tron = result.singleWhere((item) => item.network == 'TRON' && item.asset == 'TRX');

      expect(tron.derivationPath, "m/44'/195'/0'/0/0");
      expect(tron.address, 'TPiD26cc1vptLxwYmw4waHTPCNgqtZ5SCX');
      expect(tron.stableDerivationProfile, 'BIP44-195');
    });


    test('derives official Ethereum USDT on the same ERC-20 wallet address', () {
      final result = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final ethereum = result.singleWhere((item) => item.network == 'Ethereum' && item.asset == 'ETH');
      final usdt = result.singleWhere((item) => item.network == 'Ethereum' && item.asset == 'USDT');

      expect(usdt.address, ethereum.address);
      expect(usdt.derivationPath, ethereum.derivationPath);
      expect(usdt.tokenContractAddress,
          WalletAddressDerivationService.ethereumUsdtContract);
      expect(usdt.queryAddressHex, ethereum.address.substring(2).toLowerCase());
      expect(usdt.addressType, contains('ERC-20'));
    });

    test('registers the five additional official Ethereum token identities', () {
      final result = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final evm = result.singleWhere(
        (item) => item.network == 'Ethereum' && item.asset == 'ETH',
      );
      for (final symbol in ['USDC', 'DAI', 'LINK', 'LEO', 'WBT']) {
        final token = result.singleWhere(
          (item) => item.network == 'Ethereum' && item.asset == symbol,
        );
        expect(token.address, evm.address);
        expect(token.derivationPath, evm.derivationPath);
        expect(token.queryAddressHex, evm.address.substring(2).toLowerCase());
        expect(token.tokenContractAddress, isNotNull);
      }
    });

    test('registers HYPE on HyperEVM using the EVM account path', () {
      final result = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final evm = result.singleWhere(
        (item) => item.network == 'Ethereum' && item.asset == 'ETH',
      );
      final hype = result.singleWhere(
        (item) => item.network == 'HyperEVM' && item.asset == 'HYPE',
      );
      expect(hype.address, evm.address);
      expect(hype.derivationPath, evm.derivationPath);
    });

    test('derives official TRON USDT on the same TRC-20 wallet address', () {
      const tronMnemonic =
          'patch left empty genuine rain normal syrup yellow consider moon stock denial';
      final result = service.deriveFirstReceiveAddresses(tronMnemonic);
      final tron = result.singleWhere((item) => item.network == 'TRON' && item.asset == 'TRX');
      final usdt = result.singleWhere((item) => item.network == 'TRON' && item.asset == 'USDT');

      expect(usdt.address, tron.address);
      expect(usdt.derivationPath, tron.derivationPath);
      expect(usdt.tokenContractAddress,
          WalletAddressDerivationService.tronUsdtContract);
      expect(usdt.queryAddressHex, '96bb8957ad294a8920ced289a5ac85872cee8b23');
      expect(usdt.addressType, contains('TRC-20'));
    });

    test('uses requested account and receive address index', () {
      final first = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final second = service.deriveFirstReceiveAddresses(
        publicBip39Vector,
        accountIndex: 1,
        addressIndex: 2,
      );
      expect(second.first.derivationPath, "m/44'/0'/1'/0/2");
      expect(second.first.address, isNot(first.first.address));
      expect(second.singleWhere((item) => item.network == 'Ethereum' && item.asset == 'ETH').address,
          isNot(first.singleWhere((item) => item.network == 'Ethereum' && item.asset == 'ETH').address));
    });

    test('rejects invalid mnemonic checksum and invalid indexes', () {
      expect(
        () => service.deriveFirstReceiveAddresses(
          'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon',
        ),
        throwsFormatException,
      );
      expect(
        () => service.deriveFirstReceiveAddresses(publicBip39Vector, addressIndex: -1),
        throwsRangeError,
      );
      expect(
        () => service.deriveFirstReceiveAddresses(publicBip39Vector, accountIndex: 0x80000000),
        throwsRangeError,
      );
    });

    test('a BIP-39 passphrase changes all derived accounts', () {
      final withoutPassphrase = service.deriveFirstReceiveAddresses(publicBip39Vector);
      final withPassphrase = service.deriveFirstReceiveAddresses(
        publicBip39Vector,
        passphrase: 'test-only-passphrase',
      );
      expect(withPassphrase.first.address, isNot(withoutPassphrase.first.address));
    });

    test('rejects non-ASCII passphrases until NFKD normalisation is added', () {
      expect(
        () => service.deriveFirstReceiveAddresses(
          publicBip39Vector,
          passphrase: 'آزمایش',
        ),
        throwsFormatException,
      );
    });
  });
}
