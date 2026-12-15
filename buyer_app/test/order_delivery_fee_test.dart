import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/partner/order_delivery_fee.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order([Map<String, dynamic> extra = const {}]) => PartnerOrder.fromJson({
      'id': 'abcdef1234',
      'status': 'pending',
      'total': 5000,
      'delivery_type': 'delivery',
      'delivery_fee': 0,
      'delivery_fee_open': true,
      'delivery_fee_set_at': null,
      ...extra,
    });

String _plain(String s) => s.replaceAll(RegExp(r'[  ]'), ' ');

void main() {
  test('frais à fixer : seulement avant paiement et livraison', () {
    expect(_order().isDeliveryFeeToSet, isTrue);
    expect(_order({'status': 'paid'}).canSetDeliveryFee, isFalse);
    expect(_order({'status': 'cancelled'}).canSetDeliveryFee, isFalse);
    expect(_order({'delivery_status': 'delivered'}).canSetDeliveryFee, isFalse);
    expect(_order({'delivery_type': 'pickup'}).canSetDeliveryFee, isFalse);
    final set = _order({'delivery_fee': 1500, 'delivery_fee_set_at': '2026-12-14T10:00:00Z'});
    expect(set.isDeliveryFeeToSet, isFalse);
    expect(set.canSetDeliveryFee, isTrue);
    // Livraison gratuite annoncée : rien à modifier
    expect(_order({'delivery_fee_open': false}).canSetDeliveryFee, isFalse);
    // Migration 217 absente
    expect(PartnerOrder.fromJson({'id': 'o', 'status': 'pending', 'delivery_type': 'delivery', 'delivery_fee': 1500}).canSetDeliveryFee,
        isFalse);
  });

  test('client : frais en attente', () {
    expect(BoutiqueOrderDetail.fromJson({'id': 'o', 'delivery_fee_pending': true}).deliveryFeePending, isTrue);
    expect(BoutiqueOrderDetail.fromJson({'id': 'o'}).deliveryFeePending, isFalse);
  });

  test('message WhatsApp', () {
    String text(Map<String, dynamic> extra) =>
        _plain(deliveryFeeWhatsAppMessage(_order(extra), shopName: 'Chez Awa', currency: 'XOF'));
    expect(text({'customer_name': 'Modou', 'delivery_fee': 1500, 'total': 6500}),
        'Bonjour Modou, pour votre commande #ABCDEF12 chez Chez Awa, les frais de livraison sont de 1 500 FCFA. Total à payer : 6 500 FCFA.'
        '\n\n$deliveryCodeReminder');
    // Jamais le code lui-même : la boutique ne le connaît pas
    expect(text({}), contains('code de livraison'));
    expect(text({}), contains('la livraison est offerte. Total à payer : 5 000 FCFA.'));
  });

  Future<Object?> dialog(WidgetTester tester, PartnerOrder order, String amount) async {
    Object? result = 'rien';
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              result = await showDialog<double>(context: context, builder: (_) => DeliveryFeeDialog(order: order, currency: 'XOF')),
          child: const Text('ouvrir'),
        ),
      ),
    ));
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), amount);
    await tester.pump();
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('montant libre si rien n’a été annoncé', (tester) async {
    expect(await dialog(tester, _order(), '1 500'), 1500);
    expect(await dialog(tester, _order(), '0'), 0);
  });

  testWidgets('montant invalide : rien d’envoyé', (tester) async {
    expect(await dialog(tester, _order(), 'abc'), 'rien');
  });

  testWidgets('frais annoncés : hausse refusée, baisse acceptée', (tester) async {
    final announced = _order({'delivery_fee_open': false, 'delivery_fee': 1000, 'total': 6000});
    expect(await dialog(tester, announced, '1200'), 'rien');
    expect(find.textContaining('annoncés au client'), findsOneWidget);
  });

  testWidgets('frais annoncés : baisse acceptée', (tester) async {
    final announced = _order({'delivery_fee_open': false, 'delivery_fee': 1000, 'total': 6000});
    expect(await dialog(tester, announced, '500'), 500);
  });
}
