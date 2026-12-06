import 'secret_crypto_service.dart';
import 'secret_key_provider.dart';

class SecurityServices {
  SecurityServices._() {
    keyProvider = AndroidSecretKeyProvider();
    crypto = SecretCryptoService(keyProvider);
  }

  static final SecurityServices instance = SecurityServices._();

  late final AndroidSecretKeyProvider keyProvider;
  late final SecretCryptoService crypto;
}
