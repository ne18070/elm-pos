import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('le numéro d’exemple est reconnu quel que soit son format', () {
    for (final phone in ['77 123 45 67', '771234567', '+221 77 123 45 67', '00221771234567', '221-77-123-45-67']) {
      expect(isExamplePhone(phone), isTrue, reason: phone);
      expect(examplePhoneError(phone), examplePhoneMessage);
    }
  });

  test('les autres numéros passent', () {
    for (final phone in ['77 123 45 68', '76 552 15 66', '+225 77 123 45 67', '', '7712']) {
      expect(isExamplePhone(phone), isFalse, reason: phone);
    }
    expect(examplePhoneError(null), isNull);
  });
}
