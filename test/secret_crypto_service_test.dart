import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_secret/security/secret_crypto_service.dart';
import 'package:no_secret/security/secret_key_provider.dart';

class MemoryKeyProvider implements SecretKeyProvider {
  final _random = Random(42); // Deterministic test keys only; never use in production.
  List<int>? _encryption;
  List<int>? _fingerprint;

  List<int> _makeKey() => List<int>.generate(32, (_) => _random.nextInt(256));

  @override
  Future<List<int>> getOrCreateEncryptionKey() async =>
      _encryption ??= _makeKey();

  @override
  Future<List<int>> getOrCreateFingerprintKey() async =>
      _fingerprint ??= _makeKey();

  @override
  Future<bool> hasEncryptionKey() async => _encryption != null;

  @override
  Future<bool> hasFingerprintKey() async => _fingerprint != null;

  void loseEncryptionKeyForTest() => _encryption = null;
  void loseFingerprintKeyForTest() => _fingerprint = null;
}

void main() {
  late SecretCryptoService crypto;
  late MemoryKeyProvider keyProvider;

  setUp(() {
    keyProvider = MemoryKeyProvider();
    crypto = SecretCryptoService(keyProvider);
  });

  test('AES-GCM encrypt/decrypt round trip', () async {
    const phrase = 'abandon ability able about above absent';
    final encrypted = await crypto.encryptText(phrase);
    expect(encrypted, isNot(contains(phrase)));
    expect(await crypto.decryptText(encrypted), phrase);
  });

  test('tampered ciphertext is rejected', () async {
    final encrypted = await crypto.encryptText('sample secret phrase');
    final envelope = jsonDecode(encrypted) as Map<String, dynamic>;
    final ciphertext = base64Decode(envelope['ct'] as String);
    ciphertext[0] ^= 1;
    envelope['ct'] = base64Encode(ciphertext);
    expect(
      () => crypto.decryptText(jsonEncode(envelope)),
      throwsA(anything),
    );
  });

  test('decrypt refuses to create a replacement when encryption key is missing', () async {
    final encrypted = await crypto.encryptText('test-only secret');
    keyProvider.loseEncryptionKeyForTest();
    expect(() => crypto.decryptText(encrypted), throwsA(isA<StateError>()));
    expect(await keyProvider.hasEncryptionKey(), isFalse);
  });


  test('v2 envelope authenticates its associated record context', () async {
    const plaintext = 'context protected phrase';
    final envelope = await crypto.encryptText(
      plaintext,
      associatedData: 'phrase_record|id-1|batch-1',
    );
    expect((jsonDecode(envelope) as Map<String, dynamic>)['v'], 2);
    expect(
      await crypto.decryptText(
        envelope,
        associatedData: 'phrase_record|id-1|batch-1',
      ),
      plaintext,
    );
    await expectLater(
      crypto.decryptText(
        envelope,
        associatedData: 'phrase_record|other-id|batch-1',
      ),
      throwsA(anything),
    );
  });

  test('legacy v1 AES-GCM envelopes remain readable after the v2 upgrade', () async {
    const plaintext = 'legacy encrypted record';
    final key = await keyProvider.getOrCreateEncryptionKey();
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKey(key),
    );
    final legacyEnvelope = jsonEncode(<String, Object>{
      'v': 1,
      'alg': 'A256GCM',
      'nonce': base64Encode(box.nonce),
      'mac': base64Encode(box.mac.bytes),
      'ct': base64Encode(box.cipherText),
    });

    expect(await crypto.decryptText(legacyEnvelope), plaintext);
  });

  test('fingerprint is stable for normalized phrase whitespace', () async {
    final a = await crypto.fingerprintPhrase('Abandon  ability able');
    final b = await crypto.fingerprintPhrase('abandon ability able');
    expect(a, b);
  });

  test('fingerprint key loss is observable and not silently restored by has-check', () async {
    await crypto.fingerprintPhrase('test-only words');
    keyProvider.loseFingerprintKeyForTest();
    expect(await crypto.hasFingerprintKey(), isFalse);
  });
}
