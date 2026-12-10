import 'dart:convert';

import 'package:http/http.dart' as http;

import 'wallet_address_derivation_service.dart';

enum BalanceCheckStatus { complete, accountNotFound, failed }

class NativeBalanceResult {
  const NativeBalanceResult({
    required this.network,
    required this.asset,
    required this.address,
    required this.status,
    required this.provider,
    required this.checkedAt,
    this.atomicAmount,
    this.decimals,
    this.message,
  });

  final String network;
  final String asset;
  final String address;
  final BalanceCheckStatus status;
  final String provider;
  final DateTime checkedAt;
  final BigInt? atomicAmount;
  final int? decimals;
  final String? message;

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
/// seed, or private-key parameter. Native assets and official Tether USDt are
/// queried independently so a native zero never implies a token zero.
class NativeBalanceCheckService {
  NativeBalanceCheckService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    String? tronGridApiKey,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _tronGridApiKey =
            (tronGridApiKey ?? _buildTimeTronGridApiKey).trim();

  static const String _buildTimeTronGridApiKey =
      String.fromEnvironment('TRONGRID_API_KEY');
  static const String _ethereumUsdtContract =
      WalletAddressDerivationService.ethereumUsdtContract;
  static const String _tronUsdtContract =
      WalletAddressDerivationService.tronUsdtContract;

  final http.Client _client;
  final bool _ownsClient;
  final String _tronGridApiKey;
  final Duration timeout;
  bool _closed = false;

  static final Uri _bitcoinApi = Uri.https('mempool.space', '/api/address');
  static final Uri _ethereumRpc = Uri.https('ethereum-rpc.publicnode.com', '/');
  static final Uri _bscRpc = Uri.https('bsc-rpc.publicnode.com', '/');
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
    final results = <NativeBalanceResult>[];
    // Deliberately sequential: no overlapping requests are issued by this
    // service. The optional callback lets the folder scanner persist each
    // finished address before moving on to the next one.
    for (var index = 0; index < addresses.length; index++) {
      final address = addresses[index];
      final result = await checkOne(address);
      results.add(result);
      if (onResult != null) await onResult(address, result);
      onProgress?.call(index + 1, addresses.length);
    }
    return List.unmodifiable(results);
  }

  Future<NativeBalanceResult> checkOne(DerivedWalletAddress address) async {
    if (_closed) throw StateError('Balance service is closed.');
    try {
      if (address.asset == 'USDT') {
        return switch (address.network) {
          'Ethereum' => await _checkEthereumUsdt(address),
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
        'TRON' => await _checkTron(address),
        _ => _failed(address, 'این شبکه در بررسی موجودی این نسخه پشتیبانی نمی‌شود.'),
      };
    } on FormatException {
      return _failed(address, 'پاسخ سرویس معتبر نبود؛ موجودی نامشخص است.');
    } on Object {
      return _failed(address, 'ارتباط با سرویس برقرار نشد؛ موجودی نامشخص است.');
    }
  }

  Future<NativeBalanceResult> _checkBitcoin(DerivedWalletAddress address) async {
    final uri = _bitcoinApi.replace(path: '${_bitcoinApi.path}/${address.address}');
    final response = await _client.get(uri).timeout(timeout);
    if (response.statusCode != 200) {
      return _failed(
        address,
        'سرویس بیت‌کوین پاسخ ${response.statusCode} داد.',
        provider: 'mempool.space',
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
    final satoshis = chainFunded - chainSpent + mempoolFunded - mempoolSpent;
    if (satoshis.isNegative) {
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
      atomicAmount: satoshis,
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

  Future<NativeBalanceResult> _checkEthereumUsdt(
    DerivedWalletAddress address,
  ) async {
    if (!_isValidEvmAddress(address.address) ||
        address.tokenContractAddress?.toLowerCase() !=
            _ethereumUsdtContract.toLowerCase() ||
        address.queryAddressHex?.toLowerCase() !=
            address.address.substring(2).toLowerCase()) {
      return _failed(address, 'آدرس کیف پول یا قرارداد رسمی USDT معتبر نیست.');
    }

    final chainResult = await _evmRpcResult(
      rpc: _ethereumRpc,
      id: 1,
      method: 'eth_chainId',
      params: const [],
    );
    if (_hexToBigInt(chainResult) != BigInt.one) {
      return _failed(
        address,
        'RPC به شبکه اصلی اتریوم متصل نیست؛ موجودی USDT نامشخص است.',
        provider: 'PublicNode Ethereum · USDT',
      );
    }

    final balanceData = '0x70a08231${address.queryAddressHex!.padLeft(64, '0')}';
    final rawBalance = await _evmRpcResult(
      rpc: _ethereumRpc,
      id: 2,
      method: 'eth_call',
      params: [
        {'to': _ethereumUsdtContract, 'data': balanceData},
        'latest',
      ],
    );
    final tokenBalance = _hexToBigInt(rawBalance, requireWord: true);
    if (tokenBalance == null || tokenBalance.isNegative) {
      return _failed(
        address,
        'پاسخ قرارداد balanceOf معتبر نبود؛ موجودی USDT نامشخص است.',
        provider: 'PublicNode Ethereum · USDT',
      );
    }

    final rawDecimals = await _evmRpcResult(
      rpc: _ethereumRpc,
      id: 3,
      method: 'eth_call',
      params: [
        {'to': _ethereumUsdtContract, 'data': '0x313ce567'},
        'latest',
      ],
    );
    final decimalsValue = _hexToBigInt(rawDecimals, requireWord: true);
    if (decimalsValue != BigInt.from(6)) {
      return _failed(
        address,
        'دقت اعشار قرارداد با مشخصات رسمی USDT مطابقت ندارد.',
        provider: 'PublicNode Ethereum · USDT',
      );
    }

    return NativeBalanceResult(
      network: address.network,
      asset: 'USDT',
      address: address.address,
      status: BalanceCheckStatus.complete,
      provider: 'PublicNode Ethereum · Tether ERC-20',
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
    final response = await _client.post(
      _tronApi,
      headers: _tronGridHeaders,
      body: jsonEncode({'address': address.address, 'visible': true}),
    ).timeout(timeout);
    if (response.statusCode != 200) {
      return _failed(
        address,
        'TronGrid پاسخ ${response.statusCode} داد؛ موجودی نامشخص است.',
        provider: 'TronGrid',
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

    final response = await _client.post(
      _tronConstantApi,
      headers: _tronGridHeaders,
      body: jsonEncode(body),
    ).timeout(timeout);
    if (response.statusCode != 200) return null;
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

  Future<Object?> _evmRpcResult({
    required Uri rpc,
    required int id,
    required String method,
    required List<Object?> params,
  }) async {
    final response = await _client.post(
      rpc,
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    ).timeout(timeout);
    if (response.statusCode != 200) {
      throw StateError('RPC HTTP ${response.statusCode}');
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
  }) => NativeBalanceResult(
        network: address.network,
        asset: address.asset,
        address: address.address,
        status: BalanceCheckStatus.failed,
        provider: provider,
        checkedAt: DateTime.now().toUtc(),
        message: message,
      );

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

  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }
}
