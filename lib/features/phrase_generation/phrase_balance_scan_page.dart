import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/generated_phrase_repository.dart';
import '../../data/phrase_balance_scan_repository.dart';
import '../../security/native_balance_check_service.dart';
import '../../security/secret_crypto_service.dart';
import '../../security/secret_key_provider.dart';
import '../../security/wallet_address_derivation_service.dart';

class PhraseBalanceScanPage extends StatefulWidget {
  const PhraseBalanceScanPage({
    super.key,
    required this.batch,
  });

  final GeneratedBatch batch;

  @override
  State<PhraseBalanceScanPage> createState() => _PhraseBalanceScanPageState();
}

class _PhraseBalanceScanPageState extends State<PhraseBalanceScanPage>
    with WidgetsBindingObserver {
  static const Duration _minimumPhraseInterval =
      PhraseBalanceScanPolicy.minimumInterval;

  late final GeneratedPhraseRepository _phraseRepository;
  late final PhraseBalanceScanRepository _scanRepository;
  late final NativeBalanceCheckService _balanceService;

  List<Map<String, Object?>> _phraseRows = [];
  List<Map<String, Object?>> _resultRows = [];
  PhraseBalanceScanState? _scanState;
  bool _loading = true;
  bool _checking = false;
  bool _pauseRequested = false;
  bool _serviceClosed = false;
  String _message = 'در حال بارگذاری اطلاعات پوشه…';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _phraseRepository = GeneratedPhraseRepository(
      crypto: SecretCryptoService(AndroidSecretKeyProvider()),
    );
    _scanRepository = PhraseBalanceScanRepository();
    _balanceService = NativeBalanceCheckService();
    unawaited(_load());
  }

  Future<void> _load({bool forceMessage = false}) async {
    final phrases = await _phraseRepository.listEncryptedRecords(widget.batch.id);
    final state = !_checking && phrases.isNotEmpty
        ? await _scanRepository.prepare(widget.batch.id, phrases)
        : await _scanRepository.getState(widget.batch.id);
    final results = await _scanRepository.listResults(widget.batch.id);
    if (!mounted) return;
    setState(() {
      _phraseRows = phrases;
      _scanState = state;
      _resultRows = results;
      _loading = false;
      if (!_checking || forceMessage) {
        if (phrases.isEmpty) {
          _message = 'این پوشه فعلاً عبارتی برای بررسی ندارد.';
        } else if (state == null) {
          _message = 'هنوز بررسی موجودی برای این پوشه انجام نشده است.';
        } else if (state.status == 'completed') {
          _message = 'بررسی این پوشه تکمیل شده است.';
        } else if (state.status == 'in_progress') {
          _message = 'بررسی قبلی ناتمام مانده؛ برای ادامه، دکمه ادامه را بزنید.';
        } else if (state.nextAllowedAt != null) {
          _message = 'بررسی ناتمام مانده؛ پس از فاصله ایمن از همان عبارت ادامه می‌یابد.';
        } else {
          _message = state.lastCompletedPhraseNumber == 0
              ? 'آماده شروع بررسی این پوشه.'
              : 'بررسی متوقف شده و از عبارت بعدی ادامه می‌یابد.';
        }
      }
    });
  }

  Future<bool> _waitUntilAllowed(DateTime? allowedAt) async {
    if (allowedAt == null) return !_pauseRequested;
    while (!_pauseRequested) {
      final remaining = allowedAt.difference(DateTime.now().toUtc());
      if (remaining <= Duration.zero) return true;
      final sleep = remaining > const Duration(milliseconds: 250)
          ? const Duration(milliseconds: 250)
          : remaining;
      await Future.delayed(sleep);
    }
    return false;
  }

  Future<void> _startOrResume() async {
    if (_checking || _phraseRows.isEmpty) return;

    if (_scanState?.status == 'completed') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('بررسی دوباره پوشه؟'),
          content: const Text(
            'بررسی از عبارت اول شروع می‌شود و نتایج قبلی این پوشه پاک می‌شوند '
            'تا همه آدرس‌ها دوباره از ابتدا استعلام شوند.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('شروع دوباره'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await _scanRepository.reset(
        batchId: widget.batch.id,
        totalPhrases: _phraseRows.length,
      );
    }

    _pauseRequested = false;
    setState(() {
      _checking = true;
      _message = 'صف بررسی پوشه آماده می‌شود…';
    });

    try {
      final phrases = await _phraseRepository.listEncryptedRecords(widget.batch.id);
      var state = await _scanRepository.prepare(widget.batch.id, phrases);
      final pending = phrases.where((row) {
        final number = row['phrase_number'] as int? ?? 0;
        return number > state.lastCompletedPhraseNumber;
      }).toList()
        ..sort((a, b) =>
            (a['phrase_number'] as int).compareTo(b['phrase_number'] as int));

      if (pending.isEmpty) {
        await _scanRepository.complete(widget.batch.id);
        await _load();
        return;
      }

      for (final row in pending) {
        if (_pauseRequested) break;

        // Read the persisted schedule for every phrase. This also means an
        // interrupted Android process cannot restart the next phrase early.
        state = await _scanRepository.getState(widget.batch.id) ?? state;
        final allowedAt = state.nextAllowedAt == null
            ? null
            : DateTime.tryParse(state.nextAllowedAt!)?.toUtc();
        if (allowedAt != null && allowedAt.isAfter(DateTime.now().toUtc())) {
          if (mounted) {
            setState(() => _message =
                'رعایت فاصله ۱۵ ثانیه‌ای بین شروع بررسی دو عبارت…');
          }
        }
        final canContinue = await _waitUntilAllowed(allowedAt);
        if (!canContinue) break;

        final phraseNumber = row['phrase_number'] as int? ?? 0;
        final recordId = row['id'] as String;
        final startedAt = DateTime.now().toUtc();
        await _scanRepository.markPhraseStarted(
          batchId: widget.batch.id,
          totalPhrases: phrases.length,
          startedAt: startedAt,
          minimumInterval: _minimumPhraseInterval,
        );

        if (mounted) {
          setState(() => _message =
              'در حال بررسی عبارت شماره $phraseNumber از پوشه ${widget.batch.batchNumber}…');
        }

        try {
          var phrase = await _phraseRepository.revealPhrase(
            recordId: recordId,
            batchId: widget.batch.id,
            encryptedEnvelope: row['encrypted_phrase'] as String,
          );
          final addresses = const WalletAddressDerivationService()
              .deriveFirstReceiveAddresses(phrase);
          // Drop the local plaintext reference before any network request.
          phrase = '';

          // Resume only the addresses that do not already have a complete
          // provider response. This avoids re-querying successful addresses
          // when Android interrupts a phrase halfway through its address list.
          final savedResults = await _scanRepository.listPhraseResults(
            batchId: widget.batch.id,
            phraseRecordId: recordId,
          );
          final completedAddressKeys = savedResults
              .where((result) =>
                  result['result_status'] == 'complete' ||
                  result['result_status'] == 'accountNotFound')
              .map((result) =>
                  '${result['network']}|${result['asset']}|${result['public_address']}')
              .toSet();
          final pendingAddresses = addresses.where((address) =>
              !completedAddressKeys.contains(
                '${address.network}|${address.asset}|${address.address}',
              )).toList();

          await _balanceService.checkAll(
            pendingAddresses,
            onResult: (address, result) =>
                _scanRepository.saveAddressResult(
              batchId: widget.batch.id,
              phraseRecordId: recordId,
              phraseNumber: phraseNumber,
              address: address,
              result: result,
            ),
          );
          await _scanRepository.advancePhrase(
            batchId: widget.batch.id,
            phraseNumber: phraseNumber,
            expectedAddresses: addresses,
          );
        } catch (_) {
          await _scanRepository.pause(widget.batch.id);
          if (mounted) {
            setState(() => _message =
                'همه آدرس‌های عبارت شماره $phraseNumber پاسخ نهایی نگرفتند. '
                'نتایج موفق حفظ شده‌اند و فقط آدرس‌های ناموفق یا ناقص '
                'در ادامه دوباره بررسی می‌شوند.');
          }
          await _load();
          return;
        }

        await _load();
        if (_pauseRequested) break;
      }

      final latestPhrases =
          await _phraseRepository.listEncryptedRecords(widget.batch.id);
      final latestState = await _scanRepository.prepare(
        widget.batch.id,
        latestPhrases,
      );
      final hasPending = latestPhrases.any((row) =>
          (row['phrase_number'] as int? ?? 0) >
          latestState.lastCompletedPhraseNumber);

      if (hasPending) {
        await _scanRepository.pause(widget.batch.id);
      } else {
        await _scanRepository.complete(widget.batch.id);
      }
      await _load();
      if (mounted && hasPending && _pauseRequested) {
        setState(() => _message =
            'بررسی پس از تکمیل عبارت جاری متوقف شد؛ ادامه از عبارت بعدی ممکن است.');
      } else if (mounted && !hasPending) {
        setState(() => _message = 'بررسی همه عبارت‌های این پوشه تکمیل شد.');
      }
    } catch (_) {
      await _scanRepository.pause(widget.batch.id);
      if (mounted) {
        setState(() => _message =
            'خطا در بررسی این پوشه. نتیجه عبارت‌های قبلی ذخیره شده و ادامه بررسی ممکن است.');
      }
      await _load();
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      } else {
        _closeBalanceService();
      }
    }
  }

  void _requestPause() {
    if (!_checking) return;
    setState(() {
      _pauseRequested = true;
      _message = 'درخواست توقف ثبت شد؛ عبارت جاری کامل می‌شود.';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_checking) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _pauseRequested = true;
      if (mounted) {
        setState(() =>
            _message = 'برنامه به پس‌زمینه رفت؛ بررسی پس از عبارت جاری متوقف می‌شود.');
      }
    }
  }

  void _closeBalanceService() {
    if (_serviceClosed) return;
    _serviceClosed = true;
    _balanceService.close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The route cannot be popped while a scan is active. Once paused, the
    // network client can be closed normally.
    if (!_checking) _closeBalanceService();
    super.dispose();
  }

  String _amount(Map<String, Object?> row) {
    final atomic = row['atomic_amount'] as String?;
    final decimals = row['decimals'] as int?;
    if (atomic == null || decimals == null || decimals < 0 || decimals > 36) {
      return 'مقدار نامشخص';
    }
    final value = BigInt.tryParse(atomic);
    if (value == null) return 'مقدار نامشخص';
    final scale = BigInt.from(10).pow(decimals);
    final whole = value ~/ scale;
    if (decimals == 0) return whole.toString();
    final fraction = (value % scale).toString().padLeft(decimals, '0');
    final trimmed = fraction.replaceFirst(RegExp(r'0+$'), '');
    return trimmed.isEmpty ? whole.toString() : '$whole.$trimmed';
  }

  String _resultLabel(Map<String, Object?> row) {
    switch (row['result_status']) {
      case 'complete':
        return '${_amount(row)} ${row['asset']}';
      case 'accountNotFound':
        return 'حساب پیدا نشد؛ صفر تأیید نشده';
      default:
        return 'نامشخص؛ ${row['message'] ?? 'پاسخ معتبر دریافت نشد'}';
    }
  }

  String _phraseSummary(List<Map<String, Object?>> rows) {
    var positive = 0;
    var zero = 0;
    var unknown = 0;
    for (final row in rows) {
      if (row['result_status'] != 'complete') {
        unknown++;
        continue;
      }
      final amount = BigInt.tryParse(row['atomic_amount'] as String? ?? '');
      if (amount == BigInt.zero) {
        zero++;
      } else if (amount != null) {
        positive++;
      } else {
        unknown++;
      }
    }
    return '$positive مثبت · $zero صفر تأییدشده · $unknown نامشخص · ${rows.length} نتیجه ذخیره‌شده';
  }

  @override
  Widget build(BuildContext context) {
    final state = _scanState;
    final completed = state?.completedPhrases ?? 0;
    final total = _phraseRows.length;
    final progress = total == 0 ? 0.0 : (completed / total).clamp(0.0, 1.0);
    final groupedResults = <int, List<Map<String, Object?>>>{};
    for (final row in _resultRows) {
      final number = row['phrase_number'] as int;
      groupedResults.putIfAbsent(number, () => []).add(row);
    }

    return PopScope(
      canPop: !_checking,
      child: Scaffold(
        appBar: AppBar(
          title: Text('بررسی موجودی پوشه ${widget.batch.batchNumber}'),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    'فقط عبارت‌های همین پوشه بررسی می‌شوند.',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'تعداد عبارت‌ها: $total  ·  بررسی‌شده: $completed',
                  ),
                  const SizedBox(height: 10),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  Text('${(progress * 100).round()}٪'),
                  const SizedBox(height: 8),
                  Text(_message),
                  const SizedBox(height: 10),
                  Text(
                    'سرعت محدود به حداکثر ${PhraseBalanceScanPolicy.maximumPhrasesPerMinute} عبارت در دقیقه است: شروع بررسی هر عبارت '
                    'حداقل ${PhraseBalanceScanPolicy.minimumInterval.inSeconds} ثانیه پس از شروع عبارت قبلی انجام می‌شود. عبارت‌ها '
                    'به‌ترتیب و یکی‌یکی پردازش می‌شوند؛ این محدودیت، تضمین نمی‌کند '
                    'که سرویس‌دهنده‌ها هیچ محدودیت جداگانه‌ای اعمال نکنند.',
                  ),
                  const SizedBox(height: 14),
                  if (_checking)
                    OutlinedButton.icon(
                      onPressed: _requestPause,
                      icon: const Icon(Icons.pause),
                      label: const Text('توقف پس از عبارت جاری'),
                    )
                  else ...[
                    FilledButton.icon(
                      onPressed: total == 0 ? null : () => _startOrResume(),
                      icon: const Icon(Icons.play_arrow),
                      label: Text(
                        state == null ||
                                (state.lastCompletedPhraseNumber == 0 &&
                                    state.nextAllowedAt == null)
                            ? 'شروع بررسی این پوشه'
                            : state.status == 'completed'
                                ? 'بررسی دوباره این پوشه'
                                : 'ادامه بررسی این پوشه',
                      ),
                    ),
                    if (state?.status == 'completed')
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          'برای به‌روزرسانی موجودی‌ها، بررسی دوباره را انتخاب کنید.',
                        ),
                      ),
                  ],
                  const SizedBox(height: 18),
                  Text(
                    'نتایج عبارت‌های این پوشه',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (groupedResults.isEmpty)
                    const Text('هنوز نتیجه‌ای ذخیره نشده است.'),
                  for (final entry in groupedResults.entries)
                    Card(
                      child: ExpansionTile(
                        title: Text(
                          entry.key <= (state?.lastCompletedPhraseNumber ?? 0)
                              ? 'عبارت شماره ${entry.key}'
                              : 'عبارت شماره ${entry.key} · بررسی ناتمام',
                        ),
                        subtitle: Text(_phraseSummary(entry.value)),
                        children: [
                          for (final row in entry.value)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${row['network']} · ${row['asset']}'),
                                  Text(_resultLabel(row)),
                                  SelectableText(
                                    row['public_address'] as String,
                                    textDirection: TextDirection.ltr,
                                  ),
                                  Text(
                                    'مسیر: ${row['derivation_path']}',
                                    textDirection: TextDirection.ltr,
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                  if (row['message'] != null)
                                    Text(
                                      row['message'] as String,
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  Text(
                                    'آخرین بررسی: ${row['checked_at']}',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                  const Divider(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 10),
                  const Text(
                    'عبارت بازیابی، Seed و کلید خصوصی در این فرایند به سرویس‌ها '
                    'ارسال نمی‌شوند. فقط آدرس عمومی برای استعلام ارسال می‌شود. '
                    'نتیجه صفر فقط وقتی نمایش داده می‌شود که پاسخ کامل و معتبر دریافت شده باشد.',
                  ),
                ],
              ),
      ),
    );
  }
}
