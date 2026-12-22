import 'package:elm_boutique/partner/partner_screen.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('alerte « nouvelle commande » : onglet Commandes et commande à ouvrir', () {
    final alert = PartnerAlert.fromUri(Uri.parse('https://www.elm-app.click/partenaire/commandes?business=b1&commande=o1'))!;
    expect(alert.target, PartnerAlertTarget.orders);
    expect(alert.businessId, 'b1');
    expect(alert.orderId, 'o1');
  });

  test('autres alertes : atelier, livraisons, rendez-vous (lien historique)', () {
    expect(PartnerAlert.fromUri(Uri.parse('/partenaire/atelier?business=b1'))!.target, PartnerAlertTarget.workshop);
    expect(PartnerAlert.fromUri(Uri.parse('/partenaire/livraisons?business=b1'))!.target, PartnerAlertTarget.deliveries);
    final rdv = PartnerAlert.fromUri(Uri.parse('/partenaire/rendez-vous?business=b1'))!;
    expect(rdv.target, PartnerAlertTarget.appointments);
    expect(rdv.orderId, isNull);
  });

  // Liens du résumé du matin (migration 260) : la version 1.3.0 doit aussi les ouvrir
  const shop = '6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b';
  const item = '0a1b2c3d-4e5f-4a6b-8c7d-8e9f0a1b2c3d';

  test('« À la une » : lien direct de l’élément + a_la_une=1 → carte de l’espace partenaire', () {
    for (final link in [
      '/boutique/$shop?produit=$item&a_la_une=1',
      '/services/$shop?prestation=$item&a_la_une=1',
    ]) {
      final alert = PartnerAlert.fromUri(Uri.parse('https://www.elm-app.click$link'))!;
      expect(alert.target, PartnerAlertTarget.dailyPick);
      expect(alert.businessId, shop);
    }
    // Lien partagé à un client : la fiche publique, pas l'espace partenaire
    expect(PartnerAlert.fromUri(Uri.parse('/boutique/$shop?produit=$item')), isNull);
    expect(PartnerAlert.fromUri(Uri.parse('/boutique/ma-boutique?produit=$item&a_la_une=1')), isNull);
  });

  test('« À la une » : 1.3.0 lit le même lien comme un lien produit (fiche + « Partager »)', () {
    final target = parseBusinessLink('https://www.elm-app.click/boutique/$shop?produit=$item&a_la_une=1')!;
    expect(target.ref, shop);
    expect(target.productId, item);
  });

  test('conseils : /partenaire/livraisons + ecran (1.3.0 ouvre l’espace sans changer d’onglet)', () {
    PartnerAlertTarget target(String screen) =>
        PartnerAlert.fromUri(Uri.parse('/partenaire/livraisons?business=b1&ecran=$screen'))!.target;
    expect(target('catalogue'), PartnerAlertTarget.offers);
    expect(target('ma-boutique'), PartnerAlertTarget.shop);
    expect(target('inviter'), PartnerAlertTarget.invite);
    expect(target('a-la-une'), PartnerAlertTarget.dailyPick);
    final neutral = PartnerAlert.fromUri(Uri.parse('/partenaire/livraisons?business=b1'))!;
    expect(neutral.target, PartnerAlertTarget.deliveries);
    expect(neutral.businessId, 'b1');
  });

  test('pas un lien partenaire', () {
    expect(PartnerAlert.fromUri(Uri.parse('/track/abc')), isNull);
    expect(PartnerAlert.fromUri(Uri.parse('/partenaires-x')), isNull);
  });
}
