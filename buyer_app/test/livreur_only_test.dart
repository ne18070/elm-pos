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

  test('équipe d’une boutique : l’espace partenaire est l’accueil, au lancement seulement', () async {
    SharedPreferences.setMockInitialValues({'partner_team_home': true, 'partner_session_v1': '{}'});
    await PartnerSession.loadLivreurOnly();
    expect(PartnerSession.teamHome.value, isTrue);
    expect(PartnerSession.partnerHome, isTrue);

    // Pas de session : l'annuaire
    SharedPreferences.setMockInitialValues({'partner_team_home': true});
    await PartnerSession.loadLivreurOnly();
    expect(PartnerSession.partnerHome, isFalse);

    // Première connexion : rien ne change pendant l'utilisation, l'accueil change au
    // prochain lancement
    SharedPreferences.setMockInitialValues({'partner_session_v1': '{}'});
    await PartnerSession.loadLivreurOnly();
    await PartnerSession.setTeamHome(true);
    expect(PartnerSession.teamHome.value, isFalse);
    await PartnerSession.loadLivreurOnly();
    expect(PartnerSession.teamHome.value, isTrue);
  });
}
