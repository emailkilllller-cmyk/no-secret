import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/security/android_foreground_scan_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('no_secret/scan_service');
  final calls = <MethodCall>[];
  var pauseRequested = false;
  var running = false;

  setUp(() {
    calls.clear();
    pauseRequested = false;
    running = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestNotificationPermission':
          return true;
        case 'start':
          running = true;
          return null;
        case 'update':
          return null;
        case 'requestPause':
          pauseRequested = true;
          return null;
        case 'isPauseRequested':
          return pauseRequested;
        case 'isRunning':
          return running;
        case 'stop':
          running = false;
          pauseRequested = false;
          return null;
        default:
          throw MissingPluginException('Unexpected method: ${call.method}');
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start requests notification permission before starting service', () async {
    final notificationsAllowed = await AndroidForegroundScanService.start(
      batchNumber: 7,
      totalPhrases: 100,
    );

    expect(notificationsAllowed, isTrue);
    expect(calls.map((call) => call.method).toList(), [
      'requestNotificationPermission',
      'start',
    ]);
    expect(calls.last.arguments, {
      'batchNumber': 7,
      'totalPhrases': 100,
    });
    expect(await AndroidForegroundScanService.isRunning(), isTrue);
  });

  test('notification pause request is observable by the scan controller', () async {
    await AndroidForegroundScanService.requestPause();
    expect(await AndroidForegroundScanService.isPauseRequested(), isTrue);
  });

  test('progress update and stop use the shared native channel contract', () async {
    await AndroidForegroundScanService.updateProgress(
      batchNumber: 3,
      currentPhrase: 12,
      totalPhrases: 100,
    );
    expect(calls.single.method, 'update');
    expect(calls.single.arguments, {
      'batchNumber': 3,
      'currentPhrase': 12,
      'totalPhrases': 100,
    });

    await AndroidForegroundScanService.start(
      batchNumber: 3,
      totalPhrases: 100,
    );
    await AndroidForegroundScanService.stop();
    expect(await AndroidForegroundScanService.isRunning(), isFalse);
    expect(await AndroidForegroundScanService.isPauseRequested(), isFalse);
  });
}
