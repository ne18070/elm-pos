import 'package:elm_boutique/partner/delivery_departure.dart';
import 'package:elm_boutique/partner/order_delivery_fee.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order([Map<String, dynamic> extra = const {}]) => PartnerOrder.fromJson({
      'id': 'abcdef1234',
      'status': 'paid',
      'total': 5000,
      'amount_paid': 5000,
      'delivery_type': 'delivery',
      'customer_name': 'Modou',
      'customer_phone': '+221771234567',
      ...extra,
    });

String _text(PartnerOrder o) => departureWhatsAppMessage(o, shopName: 'Chez Awa', currency: 'XOF')
    .replaceAll(RegExp('[\u00a0\u202f]'), ' ');

void main() {
  test('rappel du code au départ : où le trouver, jamais le code', () {
    expect(_text(_order()), 'Bonjour Modou, votre commande #ABCDEF12 de Chez Awa est en route.\n\n$deliveryCodeReminder');
  });

  test('paiement à la livraison : montant à préparer, tu tant que les frais sont à fixer', () {
    final cod = {'status': 'pending', 'amount_paid': 0};
    expect(_text(_order(cod)), contains('Merci de préparer 5 000 FCFA.'));
    expect(_text(_order({...cod, 'delivery_fee_open': true})), isNot(contains('préparer')));
  });

  test('proposé seulement avec un numéro et pour la boutique en ligne', () {
    expect(canRemindDeliveryCode(_order()), isTrue);
    expect(canRemindDeliveryCode(_order({'source': 'boutique'})), isTrue);
    expect(canRemindDeliveryCode(_order({'source': 'pos'})), isFalse);
    expect(canRemindDeliveryCode(_order({'customer_phone': null})), isFalse);
  });
}
