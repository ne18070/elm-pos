import 'package:elm_boutique/partner/partner_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<bool> launch(Map<String, Object> saved) async {
    SharedPreferences.setMockInitialValues(saved);
    await PartnerSession.loadLivreurOnly();
    return PartnerSession.livreurOnly.value;
  }

  test('« Mes livraisons » au lancement : compte livreur encore connecté seulement', () async {
    expect(await launch({'partner_livreur_only': true, 'partner_session_v1': '{}'}), isTrue);
    expect(await launch({'partner_livreur_only': true}), isFalse);
    expect(await launch({'partner_session_v1': '{}'}), isFalse);
  });

  test('devenu gérant : l’accueil change au prochain lancement, pas en cours d’utilisation', () async {
    await launch({'partner_session_v1': '{}'});
    await PartnerSession.setLivreurOnly(true);
    expect(PartnerSession.livreurOnly.value, isTrue);
    await PartnerSession.setLivreurOnly(false);
    expect(PartnerSession.livreurOnly.value, isTrue);
    await PartnerSession.loadLivreurOnly();
    expect(PartnerSession.livreurOnly.value, isFalse);
  });
}
