import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/main.dart';

void main() {
  testWidgets('No Secret app renders five navigation destinations', (tester) async {
    await tester.pumpWidget(const NoSecretApp());

    final navigationBar = tester.widget<NavigationBar>(
      find.byType(NavigationBar),
    );
    final destinations = navigationBar.destinations
        .whereType<NavigationDestination>()
        .toList();

    expect(destinations, hasLength(5));
    expect(
      destinations.map((destination) => destination.label).toList(),
      equals([
        'خانه',
        'کیف پول‌ها',
        'تولید عبارت',
        'بررسی موجودی',
        'تنظیمات',
      ]),
    );

    // The Home page also contains a Wallets information card, so the same
    // Persian text can legitimately appear both in the page and navigation.
    expect(find.text('خانه'), findsWidgets);
  });
}
