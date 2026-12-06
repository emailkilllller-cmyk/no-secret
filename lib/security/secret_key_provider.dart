import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SecretKeyProvider {
  Future<List<int>> getOrCreateEncryptionKey();
  Future<List<int>> getOrCreateFingerprintKey();
  Future<bool> hasEncryptionKey();
  Future<bool> hasFingerprintKey();
}

class AndroidSecretKeyProvider implements SecretKeyProvider {
  AndroidSecretKeyProvider({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(resetOnError: false),
            );

  static const _encryptionKeyName = 'no_secret_encryption_key_v1';
  static const _fingerprintKeyName = 'no_secret_fingerprint_key_v1';
  static const _encryptionKeyMarker = 'no_secret_encryption_key_initialized_v1';
  static const _fingerprintKeyMarker = 'no_secret_fingerprint_key_initialized_v1';
  final FlutterSecureStorage _storage;
  final Map<String, Future<List<int>>> _pendingCreations = {};

  @override
  Future<bool> hasEncryptionKey() =>
      _storage.containsKey(key: _encryptionKeyName);

  @override
  Future<bool> hasFingerprintKey() =>
      _storage.containsKey(key: _fingerprintKeyName);

  @override
  Future<List<int>> getOrCreateEncryptionKey() =>
      _getOrCreate(_encryptionKeyName, _encryptionKeyMarker);

  @override
  Future<List<int>> getOrCreateFingerprintKey() =>
      _getOrCreate(_fingerprintKeyName, _fingerprintKeyMarker);

  Future<List<int>> _getOrCreate(String name, String markerName) {
    final pending = _pendingCreations[name];
    if (pending != null) return pending;
    final operation = _loadOrCreate(name, markerName);
    _pendingCreations[name] = operation;
    return operation.whenComplete(() => _pendingCreations.remove(name));
  }

  Future<List<int>> _loadOrCreate(String name, String markerName) async {
    final stored = await _storage.read(key: name);
    if (stored != null) {
      final decoded = base64Decode(stored);
      if (decoded.length != 32) {
        throw StateError('Stored cryptographic key has an invalid length.');
      }
      // Mark legacy keys as initialized without rotating them.
      await _storage.write(key: markerName, value: '1');
      return decoded;
    }

    final marker = await _storage.read(key: markerName);
    if (marker == '1') {
      throw StateError(
        'A previously initialized cryptographic key is missing. '
        'Refusing to generate a replacement key.',
      );
    }

    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(key: name, value: base64Encode(bytes));

    final verification = await _storage.read(key: name);
    if (verification == null) {
      throw StateError('Secure key storage did not retain the new key.');
    }
    final decoded = base64Decode(verification);
    if (decoded.length != 32) {
      throw StateError('Persisted cryptographic key has an invalid length.');
    }
    await _storage.write(key: markerName, value: '1');
    return decoded;
  }
}
