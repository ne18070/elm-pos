import 'package:elm_boutique/partner/partner_signup_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Migration 256 : un « Réessayer » après une coupure envoie le MÊME identifiant
/// (l'établissement déjà créé est renvoyé), un succès en fait oublier l'identifiant.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('le même identifiant est renvoyé à chaque essai jusqu’au succès', () async {
    final first = await pendingBusinessRequestId();
    expect(first, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(await pendingBusinessRequestId(), first);
  });

  test('deux créations lancées en même temps reçoivent le même identifiant', () async {
    final ids = await Future.wait([pendingBusinessRequestId(), pendingBusinessRequestId()]);
    expect(ids[1], ids[0]);
  });

  test('après succès : nom, activité et identifiant oubliés, nouvelle création = nouvel identifiant', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(pendingBusinessNameKey, 'Chez Awa');
    await prefs.setString(pendingBusinessKindKey, 'boutique');
    final first = await pendingBusinessRequestId();

    await clearPendingBusiness();

    expect(prefs.getString(pendingBusinessNameKey), isNull);
    expect(prefs.getString(pendingBusinessKindKey), isNull);
    expect(prefs.getString(pendingBusinessRequestKey), isNull);
    expect(await pendingBusinessRequestId(), isNot(first));
  });
}
