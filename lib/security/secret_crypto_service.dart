import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'secret_key_provider.dart';

/// Versioned AES-256-GCM envelope. The database stores only this ciphertext
/// representation, never the original phrase.
class SecretCryptoService {
  SecretCryptoService(this._keyProvider);

  final SecretKeyProvider _keyProvider;
  final AesGcm _cipher = AesGcm.with256bits();
  final Hmac _hmac = Hmac.sha256();

  Future<bool> hasEncryptionKey() => _keyProvider.hasEncryptionKey();

  Future<bool> hasFingerprintKey() => _keyProvider.hasFingerprintKey();

  Future<String> encryptText(
    String plaintext, {
    String associatedData = '',
  }) async {
    final keyBytes = await _keyProvider.getOrCreateEncryptionKey();
    if (keyBytes.length != 32) {
      throw StateError('AES-256 requires a 32-byte key.');
    }

    final box = await _cipher.encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKey(keyBytes),
      aad: utf8.encode(associatedData),
    );

    return jsonEncode(<String, Object>{
      'v': 2,
      'alg': 'A256GCM',
      'nonce': base64Encode(box.nonce),
      'mac': base64Encode(box.mac.bytes),
      'ct': base64Encode(box.cipherText),
    });
  }

  Future<String> decryptText(
    String envelope, {
    String associatedData = '',
  }) async {
    final decoded = jsonDecode(envelope);
    if (decoded is! Map<String, dynamic> ||
        (decoded['v'] != 1 && decoded['v'] != 2) ||
        decoded['alg'] != 'A256GCM' ||
        decoded['nonce'] is! String ||
        decoded['mac'] is! String ||
        decoded['ct'] is! String) {
      throw const FormatException('Unsupported encrypted-secret format.');
    }

    if (!await _keyProvider.hasEncryptionKey()) {
      throw StateError('Encryption key is missing. Refusing to create a replacement key for existing ciphertext.');
    }
    final keyBytes = await _keyProvider.getOrCreateEncryptionKey();
    if (keyBytes.length != 32) {
      throw StateError('AES-256 requires a 32-byte key.');
    }
    final box = SecretBox(
      base64Decode(decoded['ct'] as String),
      nonce: base64Decode(decoded['nonce'] as String),
      mac: Mac(base64Decode(decoded['mac'] as String)),
    );
    final clearBytes = await _cipher.decrypt(
      box,
      secretKey: SecretKey(keyBytes),
      // Version 1 envelopes predate associated data. Version 2 binds the
      // ciphertext to its database row to prevent record swapping.
      aad: decoded['v'] == 1 ? const <int>[] : utf8.encode(associatedData),
    );
    return utf8.decode(clearBytes);
  }

  /// Stable, keyed fingerprint for global duplicate detection. It is not
  /// reversible and must be retained even when a phrase is deleted.
  Future<String> fingerprintPhrase(String phrase) async {
    final normalized = phrase.trim().split(RegExp(r'\s+')).join(' ').toLowerCase();
    if (normalized.isEmpty) {
      throw ArgumentError.value(phrase, 'phrase', 'Phrase cannot be empty.');
    }
    final keyBytes = await _keyProvider.getOrCreateFingerprintKey();
    if (keyBytes.length != 32) {
      throw StateError('Fingerprint key must be exactly 32 bytes.');
    }
    final mac = await _hmac.calculateMac(
      utf8.encode(normalized),
      secretKey: SecretKey(keyBytes),
    );
    return base64UrlEncode(mac.bytes).replaceAll('=', '');
  }
}
