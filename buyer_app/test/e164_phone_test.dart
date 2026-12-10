import 'package:elm_boutique/data/client_account.dart';
import 'package:flutter_test/flutter_test.dart';

/// Numéro envoyé à Supabase Auth pour le SMS : doit correspondre à
/// public.normalize_phone, sinon la vérification ne trouve pas le compte.
void main() {
  test('numéro sénégalais à 9 chiffres : préfixe 221', () {
    expect(e164Phone('77 123 45 67'), '+221771234567');
    expect(e164Phone('33-812-34-56'), '+221338123456');
  });

  test('indicatif déjà présent, avec + ou 00', () {
    expect(e164Phone('+221 77 123 45 67'), '+221771234567');
    expect(e164Phone('00221771234567'), '+221771234567');
    expect(e164Phone('+225 07 08 09 10 11'), '+2250708091011');
  });

  test('numéro trop court refusé', () {
    expect(e164Phone('77 12'), isNull);
    expect(e164Phone(''), isNull);
  });
}
