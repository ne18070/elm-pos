import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_session.dart';
import 'package:elm_boutique/screens/checkout_screen.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BoutiqueInfo shop({Object? fee, Object? freeFrom}) => BoutiqueInfo.fromJson({
      'id': 'b',
      'name': 'Chez Awa',
      'currency': 'XOF',
      'delivery_fee': fee,
      'delivery_free_from': freeFrom,
    });

String plain(String s) => s.replaceAll(RegExp(r'[  ]'), ' ');

void main() {
  test('frais selon le panier : même règle que le serveur', () {
    expect(shop().deliveryPricing.feeFor(5000, null), isNull);
    expect(shop(fee: 1500).deliveryPricing.feeFor(5000, null), 1500);
    expect(shop(fee: 0).deliveryPricing.feeFor(5000, null), 0);
    expect(shop(fee: 1500, freeFrom: 20000).deliveryPricing.feeFor(19999, null), 1500);
    expect(shop(fee: 1500, freeFrom: 20000).deliveryPricing.feeFor(20000, null), 0);
    expect(shop(freeFrom: 20000).deliveryPricing.feeFor(5000, null), isNull);
  });

  test('montants saisis', () {
    expect(parseAmount('1 500'), 1500);
    expect(parseAmount('12,5'), 12.5);
    expect(parseAmount('abc'), isNull);
    expect(parseAmount(''), isNull);
    expect(amountInput(1500), '1500');
    expect(amountInput(12.5), '12.5');
    expect(amountInput(null), '');
  });

  test('libellé de la vitrine', () {
    expect(deliveryFeeLabel(null, null, 'XOF'), isNull);
    expect(deliveryFeeLabel(0, 20000, 'XOF'), 'Livraison gratuite');
    expect(plain(deliveryFeeLabel(1500, 20000, 'XOF')!), 'Livraison : 1 500 FCFA, gratuite dès 20 000 FCFA');
  });

  test('frais changés pendant la commande : message sans code technique', () {
    expect(orderErrorMessage('FRAIS_LIVRAISON_MODIFIES: Les frais ont changé.'), 'Les frais ont changé.');
    expect(orderErrorMessage('CODE_FUTUR: Phrase claire.'), 'Phrase claire.');
    expect(orderErrorMessage('Trop de commandes en peu de temps.'), 'Trop de commandes en peu de temps.');
  });

  test('propre boutique : message du serveur sans son code (migration 240)', () {
    expect(orderErrorMessage('PROPRE_BOUTIQUE: Ce numéro est celui de la boutique.'), 'Ce numéro est celui de la boutique.');
    expect(withoutOwnShopCode('PROPRE_BOUTIQUE: Ce numéro est celui de la boutique.'), 'Ce numéro est celui de la boutique.');
    expect(withoutOwnShopCode('Autre erreur'), 'Autre erreur');
  });

  test('commandes : frais lus, 0 avant la migration', () {
    expect(PartnerOrder.fromJson({'id': 'o', 'total': 6500, 'delivery_fee': 1500}).deliveryFee, 1500);
    expect(PartnerOrder.fromJson({'id': 'o', 'total': 5000}).deliveryFee, 0);
    expect(BoutiqueOrderDetail.fromJson({'id': 'o', 'total': 5000}).deliveryFee, 0);
  });

  testWidgets('annonce au client : frais et reste pour la livraison gratuite', (tester) async {
    Future<String> show(BoutiqueInfo info, double subtotal) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: DeliveryFeeNotice(info: info, subtotal: subtotal))),
      );
      return plain(tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).join(' | '));
    }

    expect(await show(shop(), 5000), 'Frais de livraison non indiqués : à voir avec la boutique.');
    expect(await show(shop(fee: 1500), 5000), 'Frais de livraison : 1 500 FCFA');
    expect(await show(shop(fee: 1500, freeFrom: 20000), 5000),
        'Frais de livraison : 1 500 FCFA | Plus que 15 000 FCFA d’achats pour la livraison gratuite.');
    expect(await show(shop(fee: 1500, freeFrom: 20000), 20000), 'Livraison gratuite');
  });
}
