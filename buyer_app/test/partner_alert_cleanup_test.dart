import 'package:elm_boutique/partner/partner_alert_cleanup.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order({
  String status = 'pending',
  String deliveryType = 'pickup',
  String deliveryStatus = 'pending',
  String? livreurId,
}) =>
    PartnerOrder.fromJson({
      'id': 'o1',
      'created_at': '2026-12-01T10:00:00Z',
      'status': status,
      'total': 5000,
      'amount_paid': status == 'paid' ? 5000 : 0,
      'delivery_type': deliveryType,
      'delivery_status': deliveryStatus,
      'livreur_id': livreurId,
      'items': [],
    });

void main() {
  test('tags des alertes partenaire', () {
    final order = PartnerAlertTag.parse('shop-order-abc')!;
    expect(order.kind, PartnerAlertKind.shopOrder);
    expect(order.id, 'abc');
    expect(PartnerAlertTag.parse('livreur-order-x')!.kind, PartnerAlertKind.livreurOrder);
    expect(PartnerAlertTag.parse('shop-rdv-r1')!.kind, PartnerAlertKind.appointment);
    // Autres notifications (suivi client, service, test) : jamais retirées
    expect(PartnerAlertTag.parse('shop-service-s1'), isNull);
    expect(PartnerAlertTag.parse('order-o1'), isNull);
    expect(PartnerAlertTag.parse('shop-order-'), isNull);
    expect(PartnerAlertTag.parse(null), isNull);
  });

  test('« Nouvelle commande » retirée une fois traitée', () {
    bool done(PartnerOrder? o) => shopOrderAlertDone(o, missingIsDone: true);
    expect(done(_order()), isFalse);
    expect(done(_order(status: 'paid')), isFalse);
    expect(done(_order(status: 'paid', deliveryStatus: 'delivered')), isTrue);
    expect(done(_order(status: 'cancelled')), isTrue);
    expect(done(_order(deliveryType: 'delivery')), isFalse);
    expect(done(_order(deliveryType: 'delivery', deliveryStatus: 'assigned', livreurId: 'l1')), isTrue);
    expect(done(null), isTrue);
  });

  test('« Commande attribuée » retirée une fois sortie, livrée ou retirée', () {
    bool done(PartnerOrder? o) => livreurOrderAlertDone(o, missingIsDone: true);
    final assigned = _order(deliveryType: 'delivery', deliveryStatus: 'assigned', livreurId: 'l1');
    expect(done(assigned), isFalse);
    expect(done(_order(deliveryType: 'delivery', deliveryStatus: 'out_for_delivery', livreurId: 'l1')), isTrue);
    // Confiée à un autre livreur : partner_alert_states ne la renvoie plus
    expect(done(null), isTrue);
  });

  test('demande de rendez-vous retirée après réponse', () {
    expect(appointmentAlertDone('requested', missingIsDone: true), isFalse);
    expect(appointmentAlertDone('confirmed', missingIsDone: true), isTrue);
    expect(appointmentAlertDone(null, missingIsDone: true), isTrue);
  });

  // Avec partner_alert_states (migration 209) une alerte introuvable est retirée
  // (missingIsDone: true, tests ci-dessus) ; sans elle, sur plusieurs boutiques :
  test('lecture RLS, plusieurs boutiques : une alerte introuvable peut être celle d’une autre boutique, gardée', () {
    expect(shopOrderAlertDone(null, missingIsDone: false), isFalse);
    expect(livreurOrderAlertDone(null, missingIsDone: false), isFalse);
    expect(appointmentAlertDone(null, missingIsDone: false), isFalse);
    // Retrouvée : son état décide, comme avec une seule boutique
    expect(shopOrderAlertDone(_order(status: 'cancelled'), missingIsDone: false), isTrue);
    expect(appointmentAlertDone('confirmed', missingIsDone: false), isTrue);
  });
}
