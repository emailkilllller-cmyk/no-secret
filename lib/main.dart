import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'features/phrase_generation/phrase_generation_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NoSecretApp());
}

class NoSecretApp extends StatefulWidget {
  const NoSecretApp({super.key});

  @override
  State<NoSecretApp> createState() => _NoSecretAppState();
}

class _NoSecretAppState extends State<NoSecretApp> {
  ThemeMode _themeMode = ThemeMode.system;

  void _setTheme(ThemeMode mode) => setState(() => _themeMode = mode);

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF16845B);
    return MaterialApp(
      title: 'No Secret',
      debugShowCheckedModeBanner: false,
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.light),
        scaffoldBackgroundColor: const Color(0xFFF6F8F6),
        appBarTheme: const AppBarTheme(centerTitle: true),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
        scaffoldBackgroundColor: const Color(0xFF171B19),
        appBarTheme: const AppBarTheme(centerTitle: true),
      ),
      home: MainShell(themeMode: _themeMode, onThemeChanged: _setTheme),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.themeMode, required this.onThemeChanged});
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeChanged;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final pages = [
      const HomePage(),
      const WalletsPage(),
      const PhraseGenerationPage(),
      const BalancePage(),
      SettingsPage(themeMode: widget.themeMode, onThemeChanged: widget.onThemeChanged),
    ];
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('No Secret')),
        body: SafeArea(child: pages[_index]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: (value) => setState(() => _index = value),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'خانه'),
            NavigationDestination(icon: Icon(Icons.account_balance_wallet_outlined), label: 'کیف پول‌ها'),
            NavigationDestination(icon: Icon(Icons.key_outlined), label: 'تولید عبارت'),
            NavigationDestination(icon: Icon(Icons.account_balance_outlined), label: 'بررسی موجودی'),
            NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'تنظیمات'),
          ],
        ),
      ),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) => const _PageContent(
    title: 'خانه',
    subtitle: 'نمای کلی برنامه و وضعیت بخش‌ها',
    items: [
      _InfoTile(icon: Icons.shield_outlined, title: 'حفاظت محلی', detail: 'اطلاعات حساس برای پردازش به سرویس‌های بیرونی ارسال نمی‌شوند.'),
      _InfoTile(icon: Icons.wallet_outlined, title: 'کیف پول‌ها', detail: 'کیف پول‌های ثبت‌شده و وضعیت آخرین بررسی در این بخش مدیریت می‌شوند.'),
      _InfoTile(icon: Icons.history, title: 'بررسی دستی', detail: 'بررسی موجودی فقط با اقدام شما و از صفحه همان کیف پول آغاز خواهد شد.'),
    ],
  );
}

class WalletsPage extends StatelessWidget {
  const WalletsPage({super.key});
  @override
  Widget build(BuildContext context) => const _PageContent(
    title: 'کیف پول‌ها',
    subtitle: 'فهرست کیف پول‌های شما',
    items: [
      _InfoTile(icon: Icons.add_circle_outline, title: 'افزودن کیف پول', detail: 'فرم افزودن کیف پول در مرحله مدیریت کیف پول پیاده‌سازی می‌شود.'),
      _InfoTile(icon: Icons.info_outline, title: 'هنوز کیف پولی ثبت نشده', detail: 'عبارت بازیابی یا کلید خصوصی را در گفتگو یا فایل‌های اشتراکی وارد نکنید.'),
    ],
  );
}

class BalancePage extends StatelessWidget {
  const BalancePage({super.key});
  @override
  Widget build(BuildContext context) => const _PageContent(
    title: 'بررسی موجودی',
    subtitle: 'گزارش بررسی‌ها و تغییرات قبلی',
    items: [
      _InfoTile(icon: Icons.manage_search_outlined, title: 'هنوز گزارشی وجود ندارد', detail: 'شروع بررسی فقط از صفحه اختصاصی هر کیف پول انجام می‌شود؛ این بخش برای گزارش‌هاست.'),
    ],
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.themeMode, required this.onThemeChanged});
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeChanged;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('تنظیمات', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('ظاهر برنامه'),
      const SizedBox(height: 8),
      SegmentedButton<ThemeMode>(
        segments: const [
          ButtonSegment(value: ThemeMode.system, label: Text('خودکار'), icon: Icon(Icons.brightness_auto)),
          ButtonSegment(value: ThemeMode.light, label: Text('روشن'), icon: Icon(Icons.light_mode_outlined)),
          ButtonSegment(value: ThemeMode.dark, label: Text('تاریک'), icon: Icon(Icons.dark_mode_outlined)),
        ],
        selected: {themeMode},
        onSelectionChanged: (selection) => onThemeChanged(selection.first),
      ),
      const SizedBox(height: 20),
      const _InfoTile(icon: Icons.security_outlined, title: 'امنیت', detail: 'رمزنگاری محلی، حفاظت کلیدها و سیاست عدم پشتیبان‌گیری ابری در مراحل بعدی تکمیل می‌شوند.'),
      const _InfoTile(icon: Icons.notifications_off_outlined, title: 'اعلان‌ها', detail: 'اعلان اندرویدی برای تغییر موجودی در طراحی فعال نیست.'),
      const _InfoTile(icon: Icons.info_outline, title: 'نسخه', detail: '0.1.0 — اسکلت اولیه رابط کاربری'),
    ],
  );
}

class _PageContent extends StatelessWidget {
  const _PageContent({required this.title, required this.subtitle, required this.items});
  final String title;
  final String subtitle;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(title, style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 6),
      Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
      const SizedBox(height: 16),
      ...items,
    ],
  );
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({required this.icon, required this.title, required this.detail});
  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
      title: Text(title),
      subtitle: Text(detail),
      isThreeLine: true,
    ),
  );
}
