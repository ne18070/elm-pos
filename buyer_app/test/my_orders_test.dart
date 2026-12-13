import 'package:elm_boutique/models/my_order.dart';
import 'package:flutter_test/flutter_test.dart';

MyOrder order({
  String? id,
  String? token,
  String status = 'pending',
  String source = 'boutique',
  String? delivery,
  String deliveryType = 'pickup',
  DateTime? at,
  bool local = false,
}) =>
    MyOrder(
      id: id,
      token: token,
      businessName: 'Boutique',
      createdAt: at ?? DateTime(2026, 12, 1),
      status: status,
      source: source,
      deliveryStatus: delivery,
      deliveryType: deliveryType,
      placedInApp: local,
    );

void main() {
  test('étapes : à payer, à remettre, terminée, annulée', () {
    expect(order().stage, MyOrderStage.toPay);
    expect(order(status: 'paid', delivery: 'pending').stage, MyOrderStage.toHandOver);
    expect(order(status: 'paid', delivery: 'delivered').stage, MyOrderStage.done);
    expect(order(status: 'paid', source: 'pos').stage, MyOrderStage.done);
    expect(order(status: 'refunded').stage, MyOrderStage.cancelled);
    expect(order(status: 'refunded').stageLabel, 'Remboursée');
    expect(order(status: 'paid', delivery: 'pending', deliveryType: 'delivery').stageLabel, 'Payée · à livrer');
    expect(order(status: 'paid', delivery: 'assigned', deliveryType: 'delivery').stageLabel, 'Payée · à livrer');
    expect(order(status: 'paid', delivery: 'out_for_delivery', deliveryType: 'delivery').stageLabel,
        'Payée · en route');
    expect(order(status: 'paid', delivery: 'picking', deliveryType: 'delivery').stageLabel, 'Payée · en préparation');
    expect(order(status: 'paid', delivery: 'delivered', deliveryType: 'delivery').stageLabel, 'Payée & Livrée');
    // Paiement à la livraison : le livreur est parti, le client règle à la remise
    expect(order(delivery: 'out_for_delivery', deliveryType: 'delivery').stageLabel, 'En route · à régler au livreur');
    // … et avant le départ, le client voit déjà la préparation et l'attribution
    expect(order(delivery: 'picking', deliveryType: 'delivery').stageLabel, 'En préparation · à régler au livreur');
    expect(order(delivery: 'assigned', deliveryType: 'delivery').stageLabel, 'À livrer · à régler au livreur');
    expect(order(delivery: 'pending', deliveryType: 'delivery').stageLabel, 'En attente de paiement');
  });

  test('une commande passée dans l’app est complétée par le serveur, sans doublon', () {
    final local = [order(token: 't1', local: true)];
    final server = [
      order(id: 'o1', token: 't1', status: 'paid', delivery: 'delivered'),
      order(id: 'o2', source: 'pos', status: 'paid', at: DateTime(2026, 11, 20)),
    ];
    final merged = mergeMyOrders(local, server);
    expect(merged.length, 2);
    final online = merged.firstWhere((o) => o.token == 't1');
    expect(online.placedInApp, isTrue);
    expect(online.id, 'o1');
    expect(online.stage, MyOrderStage.done);
  });

  test('en cours d’abord, puis les plus récentes ; masquées retirées', () {
    final merged = mergeMyOrders(
      [],
      [
        order(id: 'a', status: 'paid', source: 'pos', at: DateTime(2026, 12, 3)),
        order(id: 'b', status: 'pending', at: DateTime(2026, 11, 1)),
        order(id: 'c', status: 'paid', source: 'pos', at: DateTime(2026, 12, 5)),
      ],
      hidden: {'a'},
    );
    expect(merged.map((o) => o.id), ['b', 'c']);
  });

  test('aller-retour JSON d’une commande gardée sur le téléphone', () {
    final o = MyOrder(
      token: 't',
      businessName: 'B',
      createdAt: DateTime(2026, 12, 1, 10),
      total: 2500,
      status: 'pending',
      source: 'boutique',
      items: const [MyOrderItem(name: 'Encens', quantity: 2, total: 2000)],
      placedInApp: true,
    );
    final back = MyOrder.fromJson(o.toJson());
    expect(back.key, 't');
    expect(back.total, 2500);
    expect(back.itemsSummary, 'Encens ×2');
    expect(back.placedInApp, isTrue);
  });
}
