import 'package:elm_boutique/partner/orders_tab.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder order({
  String status = 'pending',
  String deliveryType = 'delivery',
  String deliveryStatus = 'pending',
  String? method,
  String? livreurId,
  double paid = 0,
}) =>
    PartnerOrder.fromJson({
      'id': '11111111-2222-3333-4444-555555555555',
      'created_at': '2026-12-01T10:00:00Z',
      'status': status,
      'total': 5000,
      'amount_paid': paid,
      'delivery_type': deliveryType,
      'delivery_status': deliveryStatus,
      'requested_payment_method': method,
      'livreur_id': livreurId,
      'livreur': livreurId == null ? null : {'name': 'Moussa'},
      'items': [],
    });

void main() {
  test('paiement à la livraison : étapes ouvertes avant l’encaissement', () {
    final cod = order(method: 'cash');
    expect(cod.isCashOnDelivery, isTrue);
    expect(cod.deliveryStepsOpen, isTrue);
    expect(cod.isAwaitingDeparture, isTrue);
    // Pas « livrée » avant d’être encaissée
    expect(cod.canHandOver, isFalse);
  });

  test('payée d’avance : encaisser d’abord, puis attribuer et sortir', () {
    final mm = order(method: 'mobile_money');
    expect(mm.isCashOnDelivery, isFalse);
    expect(mm.deliveryStepsOpen, isFalse);
    final paid = order(method: 'mobile_money', status: 'paid', paid: 5000);
    expect(paid.deliveryStepsOpen, isTrue);
    expect(paid.canHandOver, isTrue);
  });

  test('livreur et statuts de livraison', () {
    final assigned = order(method: 'cash', deliveryStatus: 'assigned', livreurId: 'l1');
    expect(assigned.livreurName, 'Moussa');
    expect(orderStatusOf(assigned).$1, 'À livrer');
    final out = order(method: 'cash', deliveryStatus: 'out_for_delivery', livreurId: 'l1');
    expect(out.isOutForDelivery, isTrue);
    expect(out.isAwaitingDeparture, isFalse);
    expect(orderStatusOf(out).$1, 'En cours de livraison');
  });

  test('retrait en boutique : inchangé', () {
    final pickup = order(deliveryType: 'pickup', method: 'cash');
    expect(pickup.isCashOnDelivery, isFalse);
    expect(pickup.canHandOver, isTrue);
  });

  test('« Préparer pour livraison » vient avant « Attribuer au livreur »', () {
    final cod = order(method: 'cash');
    expect(cod.isToPrepare, isTrue);
    final prepared = order(method: 'cash', deliveryStatus: 'picking');
    expect(prepared.isToPrepare, isFalse);
    expect(prepared.isAwaitingDeparture, isTrue);
    expect(orderStatusOf(prepared).$1, 'Préparée');
    expect(order(deliveryType: 'pickup').isToPrepare, isFalse);
  });

  test('commande encaissée non traitée : jamais « Nouvelle »', () {
    expect(orderStatusOf(order()).$1, 'Nouvelle');
    expect(orderStatusOf(order(status: 'paid', paid: 5000)).$1, 'Payée · à préparer');
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryType: 'pickup')).$1, 'Payée · à remettre');
  });
}
