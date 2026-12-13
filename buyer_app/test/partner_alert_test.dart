import 'package:elm_boutique/partner/partner_screen.dart';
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

  test('pas un lien partenaire', () {
    expect(PartnerAlert.fromUri(Uri.parse('/track/abc')), isNull);
    expect(PartnerAlert.fromUri(Uri.parse('/partenaires-x')), isNull);
  });
}
