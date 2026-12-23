import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:no_secret/security/native_balance_check_service.dart';
import 'package:no_secret/security/wallet_address_derivation_service.dart';

void main() {
  const btc = DerivedWalletAddress(
    network: 'Bitcoin', asset: 'BTC', addressType: 'Native SegWit',
    derivationPath: "m/84'/0'/0'/0/0",
    address: 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu',
  );
  const eth = DerivedWalletAddress(
    network: 'Ethereum', asset: 'ETH', addressType: 'EVM',
    derivationPath: "m/44'/60'/0'/0/0",
    address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
  );
  const bnb = DerivedWalletAddress(
    network: 'BNB Smart Chain', asset: 'BNB', addressType: 'EVM',
    derivationPath: "m/44'/60'/0'/0/0",
    address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
  );
  const ethUsdt = DerivedWalletAddress(
    network: 'Ethereum', asset: 'USDT', addressType: 'ERC-20',
    derivationPath: "m/44'/60'/0'/0/0",
    address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
    tokenContractAddress: WalletAddressDerivationService.ethereumUsdtContract,
    queryAddressHex: '9858effd232b4033e47d90003d41ec34ecaeda94',
  );
  const tron = DerivedWalletAddress(
    network: 'TRON', asset: 'TRX', addressType: 'Base58Check',
    derivationPath: "m/44'/195'/0'/0/0",
    address: 'TPiD26cc1vptLxwYmw4waHTPCNgqtZ5SCX',
  );
  const tronUsdt = DerivedWalletAddress(
    network: 'TRON', asset: 'USDT', addressType: 'TRC-20',
    derivationPath: "m/44'/195'/0'/0/0",
    address: 'TPiD26cc1vptLxwYmw4waHTPCNgqtZ5SCX',
    tokenContractAddress: WalletAddressDerivationService.tronUsdtContract,
    queryAddressHex: '96bb8957ad294a8920ced289a5ac85872cee8b23',
  );

  group('NativeBalanceCheckService', () {
    test('checkAll processes addresses sequentially and awaits each result callback', () async {
      const secondBtc = DerivedWalletAddress(
        network: 'Bitcoin',
        asset: 'BTC',
        addressType: 'Native SegWit',
        derivationPath: "m/84'/0'/0'/0/1",
        address: 'bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh',
      );
      var activeRequests = 0;
      var maximumConcurrentRequests = 0;
      final returnedCallbacks = <String>[];
      final client = MockClient((request) async {
        activeRequests++;
        if (activeRequests > maximumConcurrentRequests) {
          maximumConcurrentRequests = activeRequests;
        }
        final address = request.url.path.split('/').last;
        await Future<void>.delayed(Duration.zero);
        activeRequests--;
        return http.Response(jsonEncode({
          'address': address,
          'chain_stats': {'funded_txo_sum': 0, 'spent_txo_sum': 0},
          'mempool_stats': {'funded_txo_sum': 0, 'spent_txo_sum': 0},
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client);

      final results = await service.checkAll(
        [btc, secondBtc],
        onResult: (address, result) async {
          expect(result.status, BalanceCheckStatus.complete);
          returnedCallbacks.add(address.address);
        },
      );

      expect(results, hasLength(2));
      expect(returnedCallbacks, [btc.address, secondBtc.address]);
      expect(maximumConcurrentRequests, 1);
      service.close();
    });

    test('stops further calls to a provider after HTTP 403', () async {
      const secondBtc = DerivedWalletAddress(
        network: 'Bitcoin',
        asset: 'BTC',
        addressType: 'Native SegWit',
        derivationPath: "m/84'/0'/0'/0/1",
        address: 'bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh',
      );
      var requestCount = 0;
      final client = MockClient((request) async {
        requestCount++;
        return http.Response('forbidden', 403);
      });
      final service = NativeBalanceCheckService(client: client);
      final results = await service.checkAll([btc, secondBtc]);
      expect(requestCount, 1);
      expect(results, hasLength(2));
      expect(results.first.status, BalanceCheckStatus.failed);
      expect(results.first.forbidden, isTrue);
      expect(results.last.status, BalanceCheckStatus.failed);
      expect(results.last.forbidden, isTrue);
      service.close();
    });

    test('preserves Retry-After on a throttled provider response', () async {
      final client = MockClient((request) async => http.Response(
        'rate limited',
        429,
        headers: const {'retry-after': '7'},
      ));
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(btc);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.throttled, isTrue);
      expect(result.retryAfter, const Duration(seconds: 7));
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('adds confirmed and mempool Bitcoin UTXO amounts', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/address/${btc.address}');
        return http.Response(jsonEncode({
          'address': btc.address,
          'chain_stats': {'funded_txo_sum': 120000000, 'spent_txo_sum': 20000000},
          'mempool_stats': {'funded_txo_sum': 5000000, 'spent_txo_sum': 1000000},
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(btc);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.atomicAmount, BigInt.from(104000000));
      expect(result.confirmedAtomicAmount, BigInt.from(100000000));
      expect(result.pendingAtomicAmount, BigInt.from(4000000));
      expect(result.formattedAmount, '1.04');
      service.close();
    });

    test('keeps negative mempool delta separate from confirmed Bitcoin balance', () async {
      final client = MockClient((request) async => http.Response(jsonEncode({
        'address': btc.address,
        'chain_stats': {'funded_txo_sum': 90000000, 'spent_txo_sum': 10000000},
        'mempool_stats': {'funded_txo_sum': 1000000, 'spent_txo_sum': 3000000},
      }), 200));
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(btc);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.confirmedAtomicAmount, BigInt.from(80000000));
      expect(result.pendingAtomicAmount, BigInt.from(-2000000));
      expect(result.atomicAmount, BigInt.from(78000000));
      service.close();
    });

    test('checks the EVM chain before parsing native balance', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}), 200);
        }
        expect(body['method'], 'eth_getBalance');
        expect(body['params'][0], eth.address);
        expect(body['params'][1], 'latest');
        return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0xde0b6b3a7640000'}), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(eth);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.formattedAmount, '1');
      service.close();
    });

    test('checks native BNB only after confirming BNB Smart Chain chain ID 56', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          expect(request.url.host, 'bsc-rpc.publicnode.com');
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x38'}), 200);
        }
        expect(body['method'], 'eth_getBalance');
        expect(body['params'][0], bnb.address);
        return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x8ac7230489e80000'}), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(bnb);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.asset, 'BNB');
      expect(result.formattedAmount, '10');
      service.close();
    });

    test('rejects an EVM provider connected to the wrong chain', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['method'], 'eth_chainId');
        return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x38'}), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(eth);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('checks Ethereum USDT with eth_call and reads token decimals', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}), 200);
        }
        if (body['method'] == 'eth_getCode') {
          expect(body['id'], 2);
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x60016000'}), 200);
        }
        expect(body['method'], 'eth_call');
        final call = body['params'][0] as Map<String, dynamic>;
        expect(call['to'], WalletAddressDerivationService.ethereumUsdtContract);
        if (body['id'] == 3) {
          expect(call['data'], startsWith('0x70a08231'));
          expect(call['data'], endsWith(ethUsdt.queryAddressHex!));
          return http.Response(jsonEncode({
            'jsonrpc': '2.0', 'id': 3,
            'result': '0x${BigInt.from(12345678).toRadixString(16).padLeft(64, '0')}',
          }), 200);
        }
        expect(body['id'], 4);
        expect(call['data'], '0x313ce567');
        return http.Response(jsonEncode({
          'jsonrpc': '2.0', 'id': 4,
          'result': '0x${BigInt.from(6).toRadixString(16).padLeft(64, '0')}',
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(ethUsdt);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.asset, 'USDT');
      expect(result.formattedAmount, '12.345678');
      expect(result.decimals, 6);
      service.close();
    });

    test('checks official Ethereum USDC with its own contract and decimals', () async {
      const usdc = DerivedWalletAddress(
        network: 'Ethereum', asset: 'USDC', addressType: 'ERC-20',
        derivationPath: "m/44'/60'/0'/0/0",
        address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
        tokenContractAddress:
            WalletAddressDerivationService.ethereumUsdcContract,
        queryAddressHex: '9858effd232b4033e47d90003d41ec34ecaeda94',
      );
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}), 200);
        }
        if (body['method'] == 'eth_getCode') {
          expect(body['params'][0], WalletAddressDerivationService.ethereumUsdcContract);
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x60016000'}), 200);
        }
        final call = body['params'][0] as Map<String, dynamic>;
        expect(call['to'], WalletAddressDerivationService.ethereumUsdcContract);
        if (body['id'] == 3) {
          return http.Response(jsonEncode({
            'jsonrpc': '2.0', 'id': 3,
            'result': '0x${BigInt.from(2500000).toRadixString(16).padLeft(64, '0')}',
          }), 200);
        }
        return http.Response(jsonEncode({
          'jsonrpc': '2.0', 'id': 4,
          'result': '0x${BigInt.from(6).toRadixString(16).padLeft(64, '0')}',
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(usdc);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.asset, 'USDC');
      expect(result.formattedAmount, '2.5');
      service.close();
    });


    final evmTokens = <({String symbol, String contract, int decimals})>[
      (
        symbol: 'DAI',
        contract: WalletAddressDerivationService.ethereumDaiContract,
        decimals: 18,
      ),
      (
        symbol: 'LINK',
        contract: WalletAddressDerivationService.ethereumLinkContract,
        decimals: 18,
      ),
      (
        symbol: 'LEO',
        contract: WalletAddressDerivationService.ethereumLeoContract,
        decimals: 18,
      ),
      (
        symbol: 'WBT',
        contract: WalletAddressDerivationService.ethereumWbtContract,
        decimals: 8,
      ),
    ];
    for (final token in evmTokens) {
      test('checks official Ethereum ${token.symbol} contract and decimals', () async {
        final address = DerivedWalletAddress(
          network: 'Ethereum',
          asset: token.symbol,
          addressType: 'ERC-20',
          derivationPath: "m/44'/60'/0'/0/0",
          address: eth.address,
          tokenContractAddress: token.contract,
          queryAddressHex: eth.address.substring(2).toLowerCase(),
        );
        final client = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['method'] == 'eth_chainId') {
            return http.Response(
              jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}),
              200,
            );
          }
          if (body['method'] == 'eth_getCode') {
            expect(body['params'][0], token.contract);
            return http.Response(
              jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x60016000'}),
              200,
            );
          }
          expect(body['method'], 'eth_call');
          final call = body['params'][0] as Map<String, dynamic>;
          expect(call['to'], token.contract);
          if (body['id'] == 3) {
            expect(call['data'], endsWith(address.queryAddressHex!));
            return http.Response(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': 3,
                'result': '0x${BigInt.from(123).toRadixString(16).padLeft(64, '0')}',
              }),
              200,
            );
          }
          expect(body['id'], 4);
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 4,
              'result': '0x${BigInt.from(token.decimals).toRadixString(16).padLeft(64, '0')}',
            }),
            200,
          );
        });
        final service = NativeBalanceCheckService(client: client);
        final result = await service.checkOne(address);
        expect(result.status, BalanceCheckStatus.complete);
        expect(result.asset, token.symbol);
        expect(result.atomicAmount, BigInt.from(123));
        expect(result.decimals, token.decimals);
        service.close();
      });
    }

    test('checks native HYPE on HyperEVM only after verifying chain ID 999', () async {
      const hype = DerivedWalletAddress(
        network: 'HyperEVM',
        asset: 'HYPE',
        addressType: 'EVM native',
        derivationPath: "m/44'/60'/0'/0/0",
        address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
      );
      final client = MockClient((request) async {
        expect(request.url.host, 'rpc.hyperliquid.xyz');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(
            jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x3e7'}),
            200,
          );
        }
        expect(body['method'], 'eth_getBalance');
        return http.Response(
          jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x0'}),
          200,
        );
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(hype);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.asset, 'HYPE');
      expect(result.atomicAmount, BigInt.zero);
      expect(result.decimals, 18);
      service.close();
    });

    test('does not label Binance-Peg BSC-USD as official Tether USDT', () async {
      const bscUsdt = DerivedWalletAddress(
        network: 'BNB Smart Chain', asset: 'USDT', addressType: 'BEP-20',
        derivationPath: "m/44'/60'/0'/0/0",
        address: '0x9858EfFD232B4033E47d90003D41EC34EcaEda94',
      );
      final client = MockClient((request) async {
        fail('No contract call should be made for an unsupported official token.');
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(bscUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      expect(result.message, contains('پشتیبانی نشده'));
      service.close();
    });

    test('does not accept a malformed token response as zero', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}), 200);
        }
        if (body['id'] == 2) {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 2, 'result': '0x'}), 200);
        }
        return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 3, 'result': '0x6'}), 200);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(ethUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('requires a TronGrid API key instead of silently querying mainnet anonymously', () async {
      final client = MockClient((request) async {
        fail('No HTTP request should be made without the API key.');
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(tron);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      expect(result.message, contains('API Key'));
      service.close();
    });

    test('requires a TronGrid API key for TRON USDT as well', () async {
      final client = MockClient((request) async {
        fail('No HTTP request should be made without the API key.');
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(tronUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      expect(result.message, contains('API Key'));
      service.close();
    });

    test('does not treat a missing TRON account as a confirmed zero balance', () async {
      final client = MockClient((request) async {
        expect(request.headers['TRON-PRO-API-KEY'], 'test-api-key');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['address'], tron.address);
        expect(body['visible'], true);
        return http.Response('{}', 200);
      });
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tron);
      expect(result.status, BalanceCheckStatus.accountNotFound);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('accepts explicit existing TRON account with omitted zero balance', () async {
      final client = MockClient((request) async => http.Response(
        jsonEncode({'address': tron.address, 'create_time': 123}), 200,
      ));
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tron);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.atomicAmount, BigInt.zero);
      expect(result.formattedAmount, '0');
      service.close();
    });

    test('checks TRON USDT through read-only triggerconstantcontract calls', () async {
      var callCount = 0;
      final client = MockClient((request) async {
        expect(request.headers['TRON-PRO-API-KEY'], 'test-api-key');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['contract_address'], WalletAddressDerivationService.tronUsdtContract);
        expect(body['owner_address'], tronUsdt.address);
        expect(body['visible'], true);
        callCount++;
        if (callCount == 1) {
          expect(body['function_selector'], 'balanceOf(address)');
          expect(body['parameter'], tronUsdt.queryAddressHex!.padLeft(64, '0'));
          return http.Response(jsonEncode({
            'result': {'result': true},
            'transaction': {'ret': [{}]},
            'constant_result': [BigInt.from(2500000).toRadixString(16).padLeft(64, '0')],
          }), 200);
        }
        expect(body['function_selector'], 'decimals()');
        return http.Response(jsonEncode({
          'result': {'result': true},
          'transaction': {'ret': [{}]},
          'constant_result': [BigInt.from(6).toRadixString(16).padLeft(64, '0')],
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tronUsdt);
      expect(callCount, 2);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.asset, 'USDT');
      expect(result.formattedAmount, '2.5');
      service.close();
    });

    test('rejects TRON contract execution failure even when node request succeeded', () async {
      final client = MockClient((request) async {
        expect(request.headers['TRON-PRO-API-KEY'], 'test-api-key');
        return http.Response(jsonEncode({
          'result': {'result': true},
          'transaction': {'ret': [{'ret': 'FAILED'}]},
          // A node can return a constant_result alongside a failed execution;
          // it must never be accepted as a token balance.
          'constant_result': [BigInt.zero.toRadixString(16).padLeft(64, '0')],
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tronUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('accepts TRON documented SUCESS enum for constant calls', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final isBalanceCall = body['function_selector'] == 'balanceOf(address)';
        return http.Response(jsonEncode({
          'result': {'result': true},
          'transaction': {'ret': [{'ret': 'SUCESS'}]},
          'constant_result': [
            (isBalanceCall ? BigInt.from(7) : BigInt.from(6))
                .toRadixString(16).padLeft(64, '0'),
          ],
        }), 200);
      });
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tronUsdt);
      expect(result.status, BalanceCheckStatus.complete);
      expect(result.formattedAmount, '0.000007');
      service.close();
    });

    test('rejects TRON contractRet REVERT even when execution enum is not failed', () async {
      final client = MockClient((request) async => http.Response(jsonEncode({
        'result': {'result': true},
        'transaction': {'ret': [{'ret': 'SUCESS', 'contractRet': 'REVERT'}]},
        'constant_result': [BigInt.zero.toRadixString(16).padLeft(64, '0')],
      }), 200));
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tronUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('rejects malformed TRON transaction.ret entry', () async {
      final client = MockClient((request) async => http.Response(jsonEncode({
        'result': {'result': true},
        'transaction': {'ret': [null]},
        'constant_result': [BigInt.zero.toRadixString(16).padLeft(64, '0')],
      }), 200));
      final service = NativeBalanceCheckService(client: client, tronGridApiKey: 'test-api-key');
      final result = await service.checkOne(tronUsdt);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });

    test('does not report zero on incomplete Bitcoin response', () async {
      final client = MockClient((request) async => http.Response(
        jsonEncode({'address': btc.address, 'chain_stats': {}}), 200,
      ));
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(btc);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      expect(result.formattedAmount, isNull);
      service.close();
    });

    test('does not report zero on HTTP/provider error', () async {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['method'] == 'eth_chainId') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x1'}), 200);
        }
        return http.Response('unavailable', 503);
      });
      final service = NativeBalanceCheckService(client: client);
      final result = await service.checkOne(eth);
      expect(result.status, BalanceCheckStatus.failed);
      expect(result.atomicAmount, isNull);
      service.close();
    });
  });
}
