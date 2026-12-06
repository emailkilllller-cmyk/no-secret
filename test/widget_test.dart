import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/main.dart';

void main() {
  testWidgets('No Secret app renders five navigation destinations', (tester) async {
    await tester.pumpWidget(const NoSecretApp());
    expect(find.text('خانه'), findsWidgets);
    expect(find.text('کیف پول‌ها'), findsOneWidget);
    expect(find.text('تولید عبارت'), findsOneWidget);
    expect(find.text('بررسی موجودی'), findsOneWidget);
    expect(find.text('تنظیمات'), findsOneWidget);
  });
}
