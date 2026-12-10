import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/generated_phrase_repository.dart';
import '../../security/phrase_generation_service.dart';
import '../../security/secret_crypto_service.dart';
import '../../security/secret_key_provider.dart';
import '../../security/wallet_address_derivation_service.dart';
import 'phrase_balance_scan_page.dart';

class PhraseGenerationPage extends StatefulWidget {
  const PhraseGenerationPage({super.key});

  @override
  State<PhraseGenerationPage> createState() => _PhraseGenerationPageState();
}

class _PhraseGenerationPageState extends State<PhraseGenerationPage> {
  late final GeneratedPhraseRepository _repository;
  late final PhraseGenerationService _service;
  int _wordCount = 12;
  int _progress = 0;
  bool _running = false;
  bool _hasUnfinishedBatch = false;
  StreamSubscription<bool>? _generationSubscription;
  String _status = 'آماده';
  List<GeneratedBatch> _batches = [];

  @override
  void initState() {
    super.initState();
    _repository = GeneratedPhraseRepository(
      crypto: SecretCryptoService(AndroidSecretKeyProvider()),
    );
    _service = PhraseGenerationService(_repository);
    _running = PhraseGenerationService.isRunning;
    _generationSubscription = PhraseGenerationService.stateChanges.listen(
      (running) {
        if (!mounted) return;
        setState(() => _running = running);
        if (!running) unawaited(_refresh());
      },
    );
    unawaited(_refresh());
  }

  @override
  void dispose() {
    PhraseGenerationService.requestPause();
    final subscription = _generationSubscription;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  Future<void> _refresh() async {
    final batches = await _repository.listBatches();
    final active = await _repository.getActiveBatch();
    if (!mounted) return;
    setState(() {
      _batches = batches;
      _hasUnfinishedBatch = active != null;
      if (!_running) {
        // Prefer the active batch; otherwise restore the most recent batch.
        // This keeps progress stable when the user leaves and reopens this page.
        final current = active ?? (batches.isNotEmpty ? batches.first : null);
        if (current == null) {
          _progress = 0;
          _status = 'آماده';
        } else {
          _progress = current.status == 'completed' ? 100 : current.completedCount;
          _wordCount = current.wordCount;
          _status = current.status == 'completed'
              ? 'آخرین دسته تکمیل شده'
              : 'دسته ناتمام؛ آماده ادامه';
        }
      }
    });
  }

  Future<void> _start() async {
    if (_running) return;
    if (PhraseGenerationService.isRunning) return;
    setState(() {
      _running = true;
      _status = 'در حال تولید محلی';
    });
    try {
      final result = await _service.generateOrResumeBatch(
        wordCount: _wordCount,
        shouldPause: () => false,
        onProgress: (done, total) {
          if (mounted) setState(() => _progress = done);
        },
      );
      if (!mounted) return;
      setState(() => _status = result.paused ? 'متوقف‌شده؛ قابل ادامه' : 'تکمیل شد');
    } catch (error) {
      if (mounted) setState(() => _status = 'خطا: $error');
    } finally {
      if (mounted) {
        setState(() => _running = PhraseGenerationService.isRunning);
        await _refresh();
      }
    }
  }

  Future<void> _openBatch(GeneratedBatch batch) async {
    final rows = await _repository.listEncryptedRecords(batch.id);
    if (!mounted) return;
    final navigator = Navigator.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.78,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('دسته ${batch.batchNumber} — ${batch.wordCount} کلمه',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: rows.isEmpty
                    ? null
                    : () {
                        Navigator.pop(context);
                        navigator.push(MaterialPageRoute<void>(
                          builder: (_) => PhraseBalanceScanPage(batch: batch),
                        ));
                      },
                icon: const Icon(Icons.manage_search),
                label: const Text('بررسی موجودی همین پوشه'),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < rows.length; i++)
                _PhraseRow(
                  index: rows[i]['phrase_number'] as int? ?? (i + 1),
                  batchNumber: batch.batchNumber,
                  row: rows[i],
                  repository: _repository,
                  onDeleted: () async {
                    await _repository.deletePhrase(rows[i]['id'] as String);
                    if (context.mounted) Navigator.pop(context);
                    await _openBatch(batch);
                    await _refresh();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _batchStatusLabel(String status) => switch (status) {
        'in_progress' => 'در حال تولید',
        'interrupted' => 'متوقف‌شده',
        'completed' => 'تکمیل‌شده',
        _ => 'نامشخص',
      };

  @override
  Widget build(BuildContext context) {
    final percent = (_progress).clamp(0, 100);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('تولید عبارت', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        const Text(
          'عبارت‌ها فقط روی دستگاه تولید و به‌صورت رمز‌شده ذخیره می‌شوند. '
          'با انتخاب آیکون کیف پول کنار هر عبارت، آدرس‌های عمومی به‌صورت محلی استخراج می‌شوند. '
          'برای بررسی دسته‌ای، از زبانه «بررسی موجودی» یک پوشه را دستی انتخاب کنید؛ '
          'فقط همان پوشه اسکن می‌شود. بررسی توکن‌ها و موجودی کامل کیف پول هنوز در این مرحله وجود ندارد.',
        ),
        const SizedBox(height: 18),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 12, label: Text('۱۲ کلمه')),
            ButtonSegment(value: 24, label: Text('۲۴ کلمه')),
          ],
          selected: {_wordCount},
          onSelectionChanged: _running || _hasUnfinishedBatch
              ? null
              : (value) => setState(() => _wordCount = value.first),
        ),
        const SizedBox(height: 14),
        LinearProgressIndicator(value: percent / 100),
        const SizedBox(height: 8),
        Text('$percent٪  ·  $percent از ۱۰۰ عبارت'),
        Text(_status, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _running ? null : _start,
                icon: const Icon(Icons.play_arrow),
                label: const Text('شروع / ادامه دسته'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _running ? PhraseGenerationService.requestPause : null,
              child: const Text('توقف'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text('آرشیو دسته‌ها', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_batches.isEmpty)
          const Text('هنوز دسته‌ای ساخته نشده است.')
        else
          for (final batch in _batches)
            Card(
              child: ListTile(
                title: Text('دسته ${batch.batchNumber}'),
                subtitle: Text(
                  '${batch.completedCount}/100 · ${batch.wordCount} کلمه · '
                  '${_batchStatusLabel(batch.status)}',
                ),
                trailing: const Icon(Icons.chevron_left),
                onTap: _running ? null : () => _openBatch(batch),
              ),
            ),
        const SizedBox(height: 8),
        const Text(
          'نکته: عبارت‌ها را روی کاغذ امن یادداشت کنید. از گرفتن اسکرین‌شات یا '
          'ارسال آن‌ها برای دیگران خودداری کنید.',
        ),
      ],
    );
  }
}

class _PhraseRow extends StatefulWidget {
  const _PhraseRow({
    required this.index,
    required this.batchNumber,
    required this.row,
    required this.repository,
    required this.onDeleted,
  });

  final int index;
  final int batchNumber;
  final Map<String, Object?> row;
  final GeneratedPhraseRepository repository;
  final Future<void> Function() onDeleted;

  @override
  State<_PhraseRow> createState() => _PhraseRowState();
}

class _PhraseRowState extends State<_PhraseRow> {
  bool _revealed = false;
  String? _phrase;
  bool _loading = false;

  Future<String> _getPhrase() async {
    if (_phrase != null) return _phrase!;
    setState(() => _loading = true);
    try {
      final phrase = await widget.repository.revealPhrase(
        recordId: widget.row['id'] as String,
        batchId: widget.row['batch_id'] as int,
        encryptedEnvelope: widget.row['encrypted_phrase'] as String,
      );
      if (!mounted) return phrase;
      _phrase = phrase;
      return phrase;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleReveal() async {
    if (_revealed) {
      setState(() {
        _revealed = false;
        _phrase = null;
      });
      return;
    }
    await _getPhrase();
    if (mounted) setState(() => _revealed = true);
  }

  Future<void> _deriveAddresses() async {
    if (_loading || _deriving) return;
    setState(() => _deriving = true);
    try {
      final phrase = await _getPhrase();
      final addresses = const WalletAddressDerivationService()
          .deriveFirstReceiveAddresses(phrase);
      // Do not keep the decrypted phrase cached after this operation.
      _phrase = null;
      _revealed = false;
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => _DerivedAddressesSheet(
          addresses: addresses,
          batchNumber: widget.batchNumber,
          phraseNumber: widget.index,
        ),
      );
    } catch (error) {
      _phrase = null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('استخراج آدرس ناموفق بود: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _deriving = false);
    }
  }

  bool _deriving = false;

  @override
  void dispose() {
    _phrase = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
      child: Row(
        textDirection: TextDirection.ltr,
        children: [
          IconButton(
            tooltip: 'کپی عبارت',
            color: Colors.green,
            onPressed: () async {
              try {
                final phrase = await _getPhrase();
                if (!mounted) return;
                await Clipboard.setData(ClipboardData(text: phrase));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('عبارت کپی شد؛ مراقب محتوای کلیپ‌بورد باشید.')),
                );
              } finally {
                // Copying must not leave an additional cached plaintext copy
                // when the phrase is not intentionally visible on screen.
                if (mounted && !_revealed) {
                  setState(() => _phrase = null);
                }
              }
            },
            icon: const Icon(Icons.copy),
          ),
          IconButton(
            tooltip: 'استخراج آدرس‌های عمومی',
            onPressed: _loading || _deriving ? null : _deriveAddresses,
            icon: _deriving
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.account_balance_wallet_outlined),
          ),
          Expanded(
            child: Text(
              _revealed ? (_phrase ?? '...') : '••••••••••••',
              textAlign: TextAlign.center,
              maxLines: 3,
            ),
          ),
          IconButton(
            tooltip: _revealed ? 'مخفی‌کردن' : 'نمایش',
            onPressed: _loading ? null : _toggleReveal,
            icon: Icon(_revealed ? Icons.visibility_off : Icons.visibility),
          ),
          IconButton(
            tooltip: 'حذف',
            color: Colors.red,
            onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('حذف عبارت؟'),
                  content: const Text('عبارت از فهرست حذف می‌شود، اما اثرانگشت غیرقابل‌بازگشت آن برای جلوگیری از تولید مجدد باقی می‌ماند.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('انصراف')),
                    FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('حذف')),
                  ],
                ),
              );
              if (confirmed == true) await widget.onDeleted();
            },
            icon: const Icon(Icons.delete_outline),
          ),
          Text('${widget.index}'),
        ],
      ),
    ),
  );
}


class _DerivedAddressesSheet extends StatelessWidget {
  const _DerivedAddressesSheet({
    required this.addresses,
    required this.batchNumber,
    required this.phraseNumber,
  });

  final List<DerivedWalletAddress> addresses;
  final int batchNumber;
  final int phraseNumber;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.82,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('آدرس‌های عمومی استخراج‌شده',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                'مربوط به عبارت شماره $phraseNumber از پوشه $batchNumber',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'عبارت فقط روی دستگاه پردازش شد. برای بررسی موجودی، از زبانه '
                '«بررسی موجودی» همین پوشه را دستی انتخاب کنید. اسکن پوشه با '
                'سرعت حداکثر ۴ عبارت در دقیقه انجام می‌شود؛ این صفحه فقط آدرس‌ها '
                'را نشان می‌دهد. عبارت بازیابی و کلید خصوصی به سرویس‌ها ارسال نمی‌شوند.',
              ),
              const SizedBox(height: 12),
              for (final item in addresses)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${item.network} · ${item.asset}',
                            style: Theme.of(context).textTheme.titleMedium),
                        Text(item.addressType,
                            style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: 4),
                        SelectableText(item.address,
                            textDirection: TextDirection.ltr),
                        const SizedBox(height: 4),
                        Text('مسیر: ${item.derivationPath}',
                            textDirection: TextDirection.ltr,
                            style: Theme.of(context).textTheme.bodySmall),
                        if (item.tokenContractAddress != null) ...[
                          const SizedBox(height: 4),
                          Text('قرارداد توکن: ${item.tokenContractAddress}',
                              textDirection: TextDirection.ltr,
                              style: Theme.of(context).textTheme.bodySmall),
                        ],
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: item.address),
                              );
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('آدرس عمومی کپی شد.'),
                                ),
                              );
                            },
                            icon: const Icon(Icons.copy),
                            label: const Text('کپی آدرس'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              const Text(
                'محدوده آدرس‌های فعلی فقط شاخص دریافت ۰ از حساب ۰ است. '
                'همه آدرس‌های دیگر، شاخه تغییر، توکن‌های ناشناخته و ارزش دلاری '
                'هنوز بررسی نمی‌شوند؛ بنابراین این گزارش، موجودی کامل کیف پول نیست.',
              ),
              const SizedBox(height: 8),
              const Text(
                'هشدار آزمایشی: موتور رمزنگاری انتخاب‌شده هنوز ممیزی امنیتی مستقل نشده است؛ '
                'از این نسخه برای نگهداری دارایی واقعی استفاده نکنید.',
              ),
            ],
          ),
        ),
      );
}
