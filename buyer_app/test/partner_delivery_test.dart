import 'package:elm_boutique/partner/orders_tab.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_widgets.dart';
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
    expect(orderStatusOf(out).$1, 'À livrer · en route');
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
    expect(orderStatusOf(prepared).$1, 'En préparation');
    expect(order(deliveryType: 'pickup').isToPrepare, isFalse);
  });

  test('WhatsApp au livreur sans l’appli : commande, montant à encaisser, téléchargement', () {
    final cod = PartnerOrder.fromJson({
      'id': '11111111-2222-3333-4444-555555555555',
      'created_at': '2026-12-01T10:00:00Z',
      'status': 'pending',
      'total': 30000,
      'amount_paid': 0,
      'delivery_type': 'delivery',
      'delivery_status': 'assigned',
      'requested_payment_method': 'cash',
      'customer_name': 'Amsa',
      'customer_phone': '77 123 45 67',
      'delivery_address': '44 Cipres Al Azar',
      'livreur_id': 'l1',
      'items': [
        {'name': 'Part de veau', 'quantity': 1, 'price': 30000, 'total': 30000},
      ],
    });
    final text = livreurWhatsAppMessage(cod, shopName: 'Boucherie Tokyo', currency: 'XOF', hasAccount: true);
    expect(text, contains('Nouvelle livraison — Boucherie Tokyo'));
    expect(text, contains('Client : Amsa · +221771234567'));
    expect(text, contains('Adresse : 44 Cipres Al Azar'));
    expect(text, contains('Articles : 1 × Part de veau'));
    expect(text, contains('(paiement à la livraison)'));
    expect(text, contains('https://www.elm-app.click/telecharger'));
    expect(text, contains('compte livreur : la commande vous y attend'));

    // Frais à fixer : pas de montant, il serait trop bas
    final feeOpen = livreurWhatsAppMessage(
      PartnerOrder.fromJson({
        'id': 'o1', 'created_at': '2026-12-01T10:00:00Z', 'status': 'pending', 'source': 'boutique', 'total': 10000,
        'amount_paid': 0, 'delivery_type': 'delivery', 'delivery_status': 'assigned', 'delivery_fee': 0,
        'delivery_fee_open': true, 'delivery_fee_set_at': null, 'items': const [],
      }),
      shopName: 'B', currency: 'XOF', hasAccount: true,
    );
    expect(feeOpen, contains('montant à confirmer'));
    expect(feeOpen, isNot(contains('10')));

    final noAccount = livreurWhatsAppMessage(cod, shopName: 'B', currency: 'XOF', hasAccount: false);
    expect(noAccount, contains('La boutique vous envoie votre accès livreur'));
    expect(text, isNot(contains('Position exacte')));
  });

  test('point GPS du client : itinéraire jusqu’au point, lien dans le WhatsApp du livreur', () {
    Map<String, dynamic> json({Object? location, String? address = 'Rue 10, Médina'}) => {
          'id': 'o1',
          'created_at': '2026-12-01T10:00:00Z',
          'status': 'paid',
          'total': 5000,
          'amount_paid': 5000,
          'delivery_type': 'delivery',
          'delivery_status': 'assigned',
          'delivery_address': address,
          'delivery_location': location,
          'items': const [],
        };

    final withPoint = PartnerOrder.fromJson(json(location: {'latitude': 14.6928, 'longitude': -17.4467}));
    expect(withPoint.directionsUri.toString(),
        'https://www.google.com/maps/dir/?api=1&destination=14.692800,-17.446700');
    final text = livreurWhatsAppMessage(withPoint, shopName: 'B', currency: 'XOF', hasAccount: true);
    expect(text, contains('Adresse : Rue 10, Médina'));
    expect(text, contains('Position exacte : https://maps.google.com/?q=14.692800,-17.446700'));

    // Sans point : recherche de l'adresse saisie ; sans rien : pas d'itinéraire
    final noPoint = PartnerOrder.fromJson(json());
    expect(noPoint.deliveryLocation, isNull);
    expect(noPoint.directionsUri.toString(), contains('/maps/search/?api=1&query=Rue%2010'));
    expect(PartnerOrder.fromJson(json(address: null)).directionsUri, isNull);

    // Adresse seulement jointe au point (commande d'une autre source)
    final pointOnly = PartnerOrder.fromJson(
      json(address: null, location: {'latitude': 14.7, 'longitude': -17.4, 'address': 'Près du marché'}),
    );
    expect(pointOnly.displayAddress, 'Près du marché');
  });

  test('commande encaissée non traitée : jamais « Nouvelle », en orange', () {
    expect(orderStatusOf(order()).$1, 'Nouvelle');
    expect(orderStatusOf(order(status: 'paid', paid: 5000)), ('Payée · à préparer', StatusTone.warning));
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryType: 'pickup')).$1, 'Payée · à remettre');
  });

  test('statuts de la boutique : Nouvelle → Payée → En préparation → À livrer → Payée & Livrée', () {
    // Payée d'avance
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryStatus: 'picking')).$1, 'En préparation');
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryStatus: 'assigned')).$1, 'À livrer');
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryStatus: 'delivered')),
        ('Payée & Livrée', StatusTone.success));
    // Paiement à la livraison : encaissée par le livreur, toujours en route jusqu'à « Livrée »
    expect(orderStatusOf(order(method: 'cash', deliveryStatus: 'picking')).$1, 'En préparation');
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryStatus: 'out_for_delivery')).$1,
        'À livrer · en route');
    // Retrait en boutique : « Retirée », comme dans l'appli du client
    expect(orderStatusOf(order(deliveryType: 'pickup', deliveryStatus: 'delivered')).$1, 'Retirée · à encaisser');
    expect(orderStatusOf(order(status: 'paid', paid: 5000, deliveryType: 'pickup', deliveryStatus: 'delivered')),
        ('Payée & Retirée', StatusTone.success));
    expect(orderStatusOf(order(status: 'cancelled')).$1, 'Annulée');
    expect(orderStatusOf(order(status: 'refunded')).$1, 'Remboursée');
  });

  test('« À prendre » : une commande payée pas encore préparée n’est jamais « Nouvelle »', () {
    ClaimableOrder claimable({String status = 'pending', String deliveryStatus = 'pending'}) =>
        ClaimableOrder.fromJson({'id': 'c1', 'status': status, 'delivery_status': deliveryStatus});
    expect(claimable().stageLabel, 'Nouvelle');
    expect(claimable(status: 'paid').stageLabel, 'Payée · à préparer');
    expect(claimable(status: 'paid', deliveryStatus: 'picking').stageLabel, 'En préparation');
    expect(claimable(deliveryStatus: 'picking').stageLabel, 'En préparation');
  });
}
