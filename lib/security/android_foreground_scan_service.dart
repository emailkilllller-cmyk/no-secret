import 'package:flutter/services.dart';

/// Thin bridge to the native Android foreground service used while a folder
/// balance scan is active. The Dart scan itself remains in the app isolate;
/// the native service raises the process importance and holds a partial wake
/// lock so that this isolate can continue while the Activity is backgrounded.
class AndroidForegroundScanService {
  AndroidForegroundScanService._();

  static const MethodChannel _channel =
      MethodChannel('no_secret/scan_service');

  /// Requests notification permission when required, then starts the native
  /// foreground service. The returned bool indicates whether notifications
  /// are permitted; the service may still start when permission is denied.
  static Future<bool> start({
    required int batchNumber,
    required int totalPhrases,
  }) async {
    final notificationsAllowed =
        await _channel.invokeMethod<bool>('requestNotificationPermission') ??
            true;

    await _channel.invokeMethod<void>('start', <String, Object>{
      'batchNumber': batchNumber,
      'totalPhrases': totalPhrases,
    });

    return notificationsAllowed;
  }

  static Future<void> updateProgress({
    required int batchNumber,
    required int currentPhrase,
    required int totalPhrases,
  }) async {
    await _channel.invokeMethod<void>('update', <String, Object>{
      'batchNumber': batchNumber,
      'currentPhrase': currentPhrase,
      'totalPhrases': totalPhrases,
    });
  }


  static Future<void> requestPause() async {
    await _channel.invokeMethod<void>('requestPause');
  }

  /// Checks whether the notification action requested a pause. The flag remains set until the service stops.
  static Future<bool> isPauseRequested() async {
    return await _channel.invokeMethod<bool>('isPauseRequested') ?? false;
  }

  /// Lets the Dart controller detect a service that Android has stopped.
  static Future<bool> isRunning() async {
    return await _channel.invokeMethod<bool>('isRunning') ?? false;
  }

  static Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }
}
