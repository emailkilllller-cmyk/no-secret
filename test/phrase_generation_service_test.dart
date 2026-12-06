import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BIP-39 package generates valid 12-word and 24-word mnemonics', () {
    final twelve = bip39.generateMnemonic(strength: 128);
    final twentyFour = bip39.generateMnemonic(strength: 256);
    expect(twelve.split(' '), hasLength(12));
    expect(twentyFour.split(' '), hasLength(24));
    expect(bip39.validateMnemonic(twelve), isTrue);
    expect(bip39.validateMnemonic(twentyFour), isTrue);
  });
}
