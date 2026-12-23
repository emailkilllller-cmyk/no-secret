import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:http/http.dart' as http;

import 'adaptive_rate_limiter.dart';
import 'network_registry.dart';
import 'wallet_address_derivation_service.dart';

enum BalanceCheckStatus { complete, accountNotFound, failed }

class ProviderHttpException implements Exception {
  const ProviderHttpException(this.statusCode, {this.retryAfter});

  final int statusCode;
  final Duration? retryAfter;
}

class NativeBalanceResult {
  const NativeBalanceResult({
    required this.network,
    required this.asset,
    required this.address,
    required this.status,
    required this.provider,
    required this.checkedAt,
    this.atomicAmount,
    this.confirmedAtomicAmount,
    this.pendingAtomicAmount,
    this.decimals,
    this.message,
    this.retryAfter,
    this.throttled = false,
    this.forbidden = false,
  });

  final String network;
  final String asset;
  final String address;
  final BalanceCheckStatus status;
  final String provider;
  final DateTime checkedAt;
  /// Combined amount for compatibility with existing balance summaries.
  final BigInt? atomicAmount;
  /// Confirmed UTXO balance for Bitcoin; null for other balance types.
  final BigInt? confirmedAtomicAmount;
  /// Net unconfirmed mempool delta for Bitcoin; may be negative.
  final BigInt? pendingAtomicAmount;
  final int? decimals;
  final String? message;
  final Duration? retryAfter;
  final bool throttled;
  final bool forbidden;

  String? get formattedAmount {
    final amount = atomicAmount;
    final precision = decimals;
    if (amount == null || precision == null || precision < 0 || precision > 36) {
      return null;
    }
    final scale = BigInt.from(10).pow(precision);
    final whole = amount ~/ scale;
    if (precision == 0) return whole.toString();
    final fraction = (amount % scale).toString().padLeft(precision, '0');
    final trimmedFraction = fraction.replaceFirst(RegExp(r'0+$'), '');
    return trimmedFraction.isEmpty ? whole.toString() : '$whole.$trimmedFraction';
  }
}

/// Manual, read-only balance checks.
/// Only public addresses are sent to providers; this service has no mnemonic,
/// seed, or private-key parameter. Native assets and registered tokens are
/// queried independently so a native zero never implies a token zero.
class NativeBalanceCheckService {
  NativeBalanceCheckService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    String? tronGridApiKey,
    AdaptiveRateLimitStateStore? rateLimitStateStore,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _tronGridApiKey =
            (tronGridApiKey ?? _buildTimeTronGridApiKey).trim(),
        _rateLimiter = AdaptiveRateLimiter(stateStore: rateLimitStateStore);

  static const String _buildTimeTronGridApiKey =
      String.fromEnvironment('TRONGRID_API_KEY');
  static const String _tronUsdtContract =
      WalletAddressDerivationService.tronUsdtContract;

  final http.Client _client;
  final bool _ownsClient;
  final String _tronGridApiKey;
  final Duration timeout;
  final AdaptiveRateLimiter _rateLimiter;
  bool _closed = false;

  static final Uri _bitcoinApi = Uri.https('mempool.space', '/api/address');
  static final Uri _ethereumRpc = Uri.https('ethereum-rpc.publicnode.com', '/');
  static final Uri _bscRpc = Uri.https('bsc-rpc.publicnode.com', '/');
  static final Uri _hyperEvmRpc = Uri.https('rpc.hyperliquid.xyz', '/evm');
  static final Uri _tronApi = Uri.https('api.trongrid.io', '/wallet/getaccount');
  static final Uri _tronConstantApi =
      Uri.https('api.trongrid.io', '/wallet/triggerconstantcontract');

  Future<List<NativeBalanceResult>> checkAll(
    List<DerivedWalletAddress> addresses, {
    void Function(int completed, int total)? onProgress,
    Future<void> Function(
      DerivedWalletAddress address,
      NativeBalanceResult result,
    )? onResult,
  }) async {
    if (_closed) throw StateError('Balance service is closed.');
    await _rateLimiter.initialize();
    final results = <NativeBalanceResult>[];
    // Deliberately sequential: no overlapping requests are issued by this
    // service. The optional callback lets the folder scanner persist each
    // finished address before moving on to the next one.
    for (var index = 0; index < addresses.length; index++) {
      final address = addresses[index];
      final providerKey = _providerKey(address);
      final NativeBalanceResult result;
      if (_rateLimiter.isBlocked(providerKey)) {
        result = _failed(
          address,
          'این ارائه‌دهنده پس از پاسخ 403 تا بررسی دسترسی متوقف مانده است.',
          provider: providerKey,
          forbidden: true,
        );
      } else {
        result = await checkOne(address);
      }
      results.add(result);
      if (onResult != null) await onResult(address, result);
      onProgress?.call(index + 1, addresses.length);
    }
    return List.unmodifiable(results);
  }

  Future<NativeBalanceResult> checkOne(DerivedWalletAddress address) async {
    if (_closed) throw StateError('Balance service is closed.');
    await _rateLimiter.initialize();
    final providerKey = _providerKey(address);
    if (_rateLimiter.isBlocked(providerKey)) {
      return _failed(
        address,
        'این ارائه‌دهنده قبلاً پاسخ 403 داده و تا بررسی دسترسی متوقف مانده است.',
        provider: providerKey,
        forbidden: true,
      );
    }
    try {
      if (address.tokenContractAddress != null && address.network == 'Ethereum') {
        return await _checkEthereumToken(address);
      }
      if (address.asset == 'USDT') {
        return switch (address.network) {
          'TRON' => await _checkTronUsdt(address),
          _ => _failed(
              address,
              'USDT رسمی در این شبکه در این نسخه پشتیبانی نشده است.',
            ),
        };
      }
      return switch (address.network) {
        'Bitcoin' => await _checkBitcoin(address),
        'Ethereum' => await _checkEvm(
            address,
            rpc: _ethereumRpc,
            provider: 'PublicNode Ethereum',
            expectedChainId: 1,
          ),
        'BNB Smart Chain' => await _checkEvm(
            address,
            rpc: _bscRpc,
            provider: 'PublicNode BSC',
            expectedChainId: 56,
          ),
        'HyperEVM' => await _checkEvm(
            address,
            rpc: _hyperEvmRpc,
            provider: 'Hyperliquid HyperEVM',
            expectedChainId: 999,
          ),
        'TRON' => await _checkTron(address),
        _ => _failed(address, 'این شبکه در بررسی موجودی این نسخه پشتیبانی نمی‌شود.'),
      };
    } on ProviderHttpException catch (error) {
      return _failed(
        address,
        'ارائه‌دهنده پاسخ HTTP ${error.statusCode} داد؛ موجودی نامشخص است.',
        provider: _providerKey(address),
        retryAfter: error.retryAfter,
        throttled: error.statusCode == 429,
        forbidden: error.statusCode == 403,
      );
    } on FormatException {
      final providerKey = _providerKey(address);
      await _rateLimiter.recordFailure(providerKey);
      return _failed(
        address,
        'پاسخ سرویس معتبر نبود؛ موجودی نامشخص است.',
        provider: providerKey,
      );
    } on Object {
      return _failed(
        address,
        'ارتباط با سرویس برقرار نشد؛ موجودی نامشخص است.',
        provider: _providerKey(address),
      );
    }
  }

  Future<NativeBalanceResult> _checkBitcoin(DerivedWalletAddress address) async {
    final uri = _bitcoinApi.replace(path: '${_bitcoinApi.path}/${address.address}');
    final response = await _providerGet('mempool.space', uri);
    if (response.statusCode != 200) {
      return _failed(
        address,
        'سرویس بیت‌کوین پاسخ ${response.statusCode} داد.',
        provider: 'mempool.space',
        retryAfter: _retryAfter(response.headers),
        throttled: response.statusCode == 429,
        forbidden: response.statusCode == 403,
      );
    }
    final data = _decodeObject(response.body);
    if (data['address'] != address.address) {
      return _failed(
        address,
        'آدرس پاسخ با آدرس درخواست‌شده یکسان نیست.',
        provider: 'mempool.space',
      );
    }
    final chain = _object(data['chain_stats']);
    final mempool = _object(data['mempool_stats']);
    final chainFunded = _readInteger(chain['funded_txo_sum']);
    final chainSpent = _readInteger(chain['spent_txo_sum']);
    final mempoolFunded = _readInteger(mempool['funded_txo_sum']);
    final mempoolSpent = _readInteger(mempool['spent_txo_sum']);
    if (chainFunded == null || chainSpent == null ||
        mempoolFunded == null || mempoolSpent == null) {
      return _failed(
        address,
        'آمار کامل زنجیره یا ممپول دریافت نشد.',
        provider: 'mempool.space',
      );
    }
    final confirmedSatoshis = chainFunded - chainSpent;
    final pendingSatoshis = mempoolFunded - mempoolSpent;
    final totalSatoshis = confirmedSatoshis + pendingSatoshis;
    // A mempool delta may be negative when an unconfirmed spend consumes
    // confirmed UTXOs. Confirmed balance and final total must not be negative.
    if (confirmedSatoshis.isNegative || totalSatoshis.isNegative) {
      return _failed(
        address,
        'مقدار پاسخ بیت‌کوین نامعتبر است.',
        provider: 'mempool.space',
      );
    }
    return NativeBalanceResult(
      network: address.network,
      asset: 'BTC',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'mempool.space',
      checkedAt: DateTime.now().toUtc(),
      atomicAmount: totalSatoshis,
      confirmedAtomicAmount: confirmedSatoshis,
      pendingAtomicAmount: pendingSatoshis,
      decimals: 8,
    );
  }

  Future<NativeBalanceResult> _checkEvm(
    DerivedWalletAddress address, {
    required Uri rpc,
    required String provider,
    required int expectedChainId,
  }) async {
    if (!_isValidEvmAddress(address.address)) {
      return _failed(address, 'قالب آدرس EVM معتبر نیست.', provider: provider);
    }
    final chainResult = await _evmRpcResult(
      rpc: rpc,
      id: 1,
      method: 'eth_chainId',
      params: const [],
    );
    final actualChainId = _hexToBigInt(chainResult);
    if (actualChainId != BigInt.from(expectedChainId)) {
      return _failed(
        address,
        'شناسه زنجیره RPC با شبکه مورد انتظار یکسان نیست؛ موجودی نامشخص است.',
        provider: provider,
      );
    }
    final result = await _evmRpcResult(
      rpc: rpc,
      id: 2,
      method: 'eth_getBalance',
      params: [address.address, 'latest'],
    );
    final wei = _hexToBigInt(result);
    if (wei == null || wei.isNegative) {
      return _failed(address, 'مقدار موجودی در پاسخ RPC معتبر نیست.', provider: provider);
    }
    return NativeBalanceResult(
      network: address.network,
      asset: address.asset,
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: provider,
      checkedAt: DateTime.now().toUtc(),
      atomicAmount: wei,
      decimals: 18,
    );
  }

  Future<NativeBalanceResult> _checkEthereumToken(
    DerivedWalletAddress address,
  ) async {
    final definition = NetworkRegistry.find(
      network: address.network,
      asset: address.asset,
      contractAddress: address.tokenContractAddress,
    );
    final contract = address.tokenContractAddress;
    final expectedDecimals = definition?.decimals ?? -1;
    if (!_isValidEvmAddress(address.address) ||
        definition == null ||
        !definition.scanReady ||
        contract == null ||
        !_isValidEvmAddress(contract) ||
        expectedDecimals < 0 ||
        address.queryAddressHex?.toLowerCase() !=
            address.address.substring(2).toLowerCase()) {
      return _failed(address, 'آدرس کیف پول یا قرارداد رسمی توکن معتبر نیست.');
    }

    final rpc = _ethereumRpc;
    final provider = 'PublicNode Ethereum · ${address.asset}';
    final chainResult = await _evmRpcResult(
      rpc: rpc,
      id: 1,
      method: 'eth_chainId',
      params: const [],
    );
    if (_hexToBigInt(chainResult) != BigInt.one) {
      return _failed(
        address,
        'RPC به شبکه اصلی اتریوم متصل نیست؛ موجودی نامشخص است.',
        provider: provider,
      );
    }

    final code = await _evmRpcResult(
      rpc: rpc,
      id: 2,
      method: 'eth_getCode',
      params: [contract, 'latest'],
    );
    if (code is! String || !RegExp(r'^0x[0-9a-fA-F]+$').hasMatch(code) ||
        code == '0x' || code == '0x0') {
      return _failed(
        address,
        'روی آدرس قرارداد انتخاب‌شده کد قرارداد تأیید نشد.',
        provider: provider,
      );
    }

    final balanceData = '0x70a08231${address.queryAddressHex!.padLeft(64, '0')}';
    final rawBalance = await _evmRpcResult(
      rpc: rpc,
      id: 3,
      method: 'eth_call',
      params: [
        {'to': contract, 'data': balanceData},
        'latest',
      ],
    );
    final tokenBalance = _hexToBigInt(rawBalance, requireWord: true);
    if (tokenBalance == null || tokenBalance.isNegative) {
      return _failed(
        address,
        'پاسخ قرارداد balanceOf معتبر نبود؛ موجودی نامشخص است.',
        provider: provider,
      );
    }

    final rawDecimals = await _evmRpcResult(
      rpc: rpc,
      id: 4,
      method: 'eth_call',
      params: [
        {'to': contract, 'data': '0x313ce567'},
        'latest',
      ],
    );
    final decimalsValue = _hexToBigInt(rawDecimals, requireWord: true);
    if (decimalsValue != BigInt.from(expectedDecimals)) {
      return _failed(
        address,
        'دقت اعشار قرارداد با مشخصات ثبت‌شده ${address.asset} مطابقت ندارد.',
        provider: provider,
      );
    }

    return NativeBalanceResult(
      network: address.network,
      asset: address.asset,
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: provider,
      checkedAt: DateTime.now().toUtc(),
      atomicAmount: tokenBalance,
      decimals: decimalsValue!.toInt(),
    );
  }

  Future<NativeBalanceResult> _checkTron(DerivedWalletAddress address) async {
    if (_tronGridApiKey.isEmpty) {
      return _failed(
        address,
        'برای بررسی TRON در شبکه اصلی، API Key سرویس TronGrid باید در تنظیمات ساخت برنامه تعریف شود؛ موجودی بررسی نشده است.',
        provider: 'TronGrid',
      );
    }
    final response = await _providerPost(
      'trongrid',
      _tronApi,
      headers: _tronGridHeaders,
      body: jsonEncode({'address': address.address, 'visible': true}),
    );
    if (response.statusCode != 200) {
      return _failed(
        address,
        'TronGrid پاسخ ${response.statusCode} داد؛ موجودی نامشخص است.',
        provider: 'TronGrid',
        retryAfter: _retryAfter(response.headers),
        throttled: response.statusCode == 429,
        forbidden: response.statusCode == 403,
      );
    }
    final data = _decodeObject(response.body);
    if (data.isEmpty) {
      return NativeBalanceResult(
        network: address.network,
        asset: 'TRX',
        address: address.address,
        status: BalanceCheckStatus.accountNotFound,
        provider: 'TronGrid',
        checkedAt: DateTime.now().toUtc(),
        message: 'حساب در وضعیت فعلی شبکه پیدا نشد؛ این نتیجه به معنی موجودی صفر قطعی نیست.',
      );
    }
    if (data.containsKey('Error') || data.containsKey('error') ||
        data['address'] != address.address) {
      return _failed(address, 'پاسخ حساب TRON نامعتبر یا ناسازگار است.', provider: 'TronGrid');
    }
    // Official TRON API documents that an existing zero-balance account may
    // omit `balance`; an empty object, by contrast, means account not found.
    final rawBalance = data.containsKey('balance') ? _readInteger(data['balance']) : BigInt.zero;
    if (rawBalance == null || rawBalance.isNegative) {
      return _failed(address, 'مقدار TRX در پاسخ معتبر نیست.', provider: 'TronGrid');
    }
    return NativeBalanceResult(
      network: address.network,
      asset: 'TRX',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'TronGrid',
      checkedAt: DateTime.now().toUtc(),
      atomicAmount: rawBalance,
      decimals: 6,
    );
  }

  Future<NativeBalanceResult> _checkTronUsdt(
    DerivedWalletAddress address,
  ) async {
    if (_tronGridApiKey.isEmpty) {
      return _failed(
        address,
        'برای بررسی TRC-20 در شبکه اصلی، API Key سرویس TronGrid باید در تنظیمات ساخت برنامه تعریف شود؛ موجودی بررسی نشده است.',
        provider: 'TronGrid · USDT',
      );
    }
    final queryAddressHex = address.queryAddressHex;
    if (address.tokenContractAddress != _tronUsdtContract ||
        queryAddressHex == null ||
        !RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(queryAddressHex) ||
        !address.address.startsWith('T')) {
      return _failed(address, 'آدرس عمومی یا قرارداد رسمی TRC-20 USDT معتبر نیست.');
    }

    final rawBalance = await _tronConstantCall(
      ownerAddress: address.address,
      functionSelector: 'balanceOf(address)',
      parameter: queryAddressHex.toLowerCase().padLeft(64, '0'),
    );
    if (rawBalance == null) {
      return _failed(
        address,
        'پاسخ قرارداد balanceOf در TRON معتبر نبود؛ موجودی USDT نامشخص است.',
        provider: 'TronGrid · USDT',
      );
    }
    final rawDecimals = await _tronConstantCall(
      ownerAddress: address.address,
      functionSelector: 'decimals()',
    );
    if (rawDecimals != BigInt.from(6)) {
      return _failed(
        address,
        'دقت اعشار قرارداد با مشخصات رسمی USDT مطابقت ندارد.',
        provider: 'TronGrid · USDT',
      );
    }

    return NativeBalanceResult(
      network: address.network,
      asset: 'USDT',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'TronGrid · Tether TRC-20',
      checkedAt: DateTime.now().toUtc(),
      atomicAmount: rawBalance,
      decimals: rawDecimals!.toInt(),
    );
  }

  Future<BigInt?> _tronConstantCall({
    required String ownerAddress,
    required String functionSelector,
    String? parameter,
  }) async {
    final body = <String, Object?>{
      'contract_address': _tronUsdtContract,
      'function_selector': functionSelector,
      'owner_address': ownerAddress,
      'visible': true,
    };
    if (parameter != null) body['parameter'] = parameter;

    final response = await _providerPost(
      'trongrid',
      _tronConstantApi,
      headers: _tronGridHeaders,
      body: jsonEncode(body),
    );
    if (response.statusCode != 200) {
      throw ProviderHttpException(
        response.statusCode,
        retryAfter: _retryAfter(response.headers),
      );
    }
    final data = _decodeObject(response.body);
    final callStatus = _object(data['result']);
    if (callStatus['result'] != true) return null;

    // TRON may return result.result=true when the node successfully handled
    // the simulation request even though the contract execution itself failed.
    // Reject an explicit contract-level FAILED result rather than interpreting
    // any accompanying constant_result as a valid token balance.
    final transaction = _object(data['transaction']);
    final transactionReturns = transaction['ret'];
    if (transactionReturns is! List || transactionReturns.isEmpty) return null;
    final rawFirstReturn = transactionReturns.first;
    if (rawFirstReturn is! Map<String, dynamic>) return null;
    final firstReturn = rawFirstReturn;

    // TRON's official response may encode default success as an empty object
    // in transaction.ret[0]. When present, the enum is documented as SUCESS
    // (or FAILED), while contractRet carries SUCCESS/REVERT/etc. Do not require
    // a non-standard `ret: SUCCESS` value, but reject every explicit failure
    // and every unknown non-empty status.
    final executionStatus = firstReturn['ret'];
    if (executionStatus == 'FAILED') return null;
    if (executionStatus != null &&
        executionStatus != 'SUCESS' &&
        executionStatus != 'SUCCESS') {
      return null;
    }
    final contractStatus = firstReturn['contractRet'];
    if (contractStatus != null && contractStatus != 'SUCCESS') return null;

    final constantResult = data['constant_result'];
    if (constantResult is! List || constantResult.length != 1 ||
        constantResult.first is! String) {
      return null;
    }
    return _hexToBigInt('0x${constantResult.first as String}', requireWord: true);
  }

  Map<String, String> get _tronGridHeaders => {
        'content-type': 'application/json',
        'accept': 'application/json',
        'TRON-PRO-API-KEY': _tronGridApiKey,
      };

  Future<http.Response> _providerGet(String provider, Uri uri) =>
      _sendProviderRequest(provider, () => _client.get(uri));

  Future<http.Response> _providerPost(
    String provider,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) =>
      _sendProviderRequest(
        provider,
        () => _client.post(uri, headers: headers, body: body),
      );

  Future<http.Response> _sendProviderRequest(
    String provider,
    Future<http.Response> Function() send,
  ) async {
    if (_rateLimiter.isBlocked(provider)) {
      throw const ProviderHttpException(403);
    }
    await _rateLimiter.waitTurn(provider);
    try {
      final response = await send().timeout(timeout);
      if (response.statusCode == 200) {
        await _rateLimiter.recordSuccess(provider);
      } else {
        await _rateLimiter.recordFailure(
          provider,
          throttled: response.statusCode == 429,
          retryAfter: _retryAfter(response.headers),
        );
        if (response.statusCode == 403) {
          await _rateLimiter.blockProvider(provider);
        }
      }
      return response;
    } on Object {
      await _rateLimiter.recordFailure(provider);
      rethrow;
    }
  }

  String _providerKeyForRpc(Uri rpc) => switch (rpc.host) {
        'ethereum-rpc.publicnode.com' => 'ethereum-rpc',
        'bsc-rpc.publicnode.com' => 'bsc-rpc',
        'rpc.hyperliquid.xyz' => 'hyperliquid-hyperevm-rpc',
        _ => rpc.host,
      };

  Future<Object?> _evmRpcResult({
    required Uri rpc,
    required int id,
    required String method,
    required List<Object?> params,
  }) async {
    final response = await _providerPost(
      _providerKeyForRpc(rpc),
      rpc,
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    if (response.statusCode != 200) {
      throw ProviderHttpException(
        response.statusCode,
        retryAfter: _retryAfter(response.headers),
      );
    }
    final data = _decodeObject(response.body);
    if (data['jsonrpc'] != '2.0' || data['id'] != id || data.containsKey('error')) {
      throw const FormatException('Invalid JSON-RPC response.');
    }
    return data['result'];
  }

  BigInt? _hexToBigInt(Object? value, {bool requireWord = false}) {
    if (value is! String || !RegExp(r'^0x[0-9a-fA-F]+$').hasMatch(value)) {
      return null;
    }
    final digits = value.substring(2);
    if (requireWord && digits.length != 64) return null;
    return BigInt.tryParse(digits, radix: 16);
  }

  bool _isValidEvmAddress(String address) =>
      RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(address);

  NativeBalanceResult _failed(
    DerivedWalletAddress address,
    String message, {
    String provider = 'نامشخص',
    Duration? retryAfter,
    bool throttled = false,
    bool forbidden = false,
  }) => NativeBalanceResult(
        network: address.network,
        asset: address.asset,
        address: address.address,
        status: BalanceCheckStatus.failed,
        provider: provider,
        checkedAt: DateTime.now().toUtc(),
        message: message,
        retryAfter: retryAfter,
        throttled: throttled,
        forbidden: forbidden,
      );

  String _providerKey(DerivedWalletAddress address) => switch (address.network) {
        'Bitcoin' => 'mempool.space',
        'Ethereum' => 'ethereum-rpc',
        'BNB Smart Chain' => 'bsc-rpc',
        'HyperEVM' => 'hyperliquid-hyperevm-rpc',
        'TRON' => 'trongrid',
        _ => 'unsupported:${address.network}',
      };

  Duration? _retryAfter(Map<String, String> headers) {
    final value = headers['retry-after']?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds);
    }
    DateTime? date = DateTime.tryParse(value)?.toUtc();
    if (date == null) {
      try {
        date = HttpDate.parse(value).toUtc();
      } on FormatException {
        return null;
      }
    }
    final delay = date.difference(DateTime.now().toUtc());
    return delay.isNegative ? Duration.zero : delay;
  }

  Map<String, dynamic> _decodeObject(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected JSON object.');
    }
    return decoded;
  }

  Map<String, dynamic> _object(Object? value) =>
      value is Map<String, dynamic> ? value : <String, dynamic>{};

  BigInt? _readInteger(Object? value) {
    if (value is int) return BigInt.from(value);
    if (value is String) return BigInt.tryParse(value);
    return null;
  }

  /// Clears a persisted provider pause only after the user has reviewed and
  /// corrected the provider's access configuration.
  Future<void> resetProviderAccess(String provider) =>
      _rateLimiter.resetProvider(provider);

  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }
}
