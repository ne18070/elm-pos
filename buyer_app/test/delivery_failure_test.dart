import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/partner/delivery_failure.dart';
import 'package:elm_boutique/partner/orders_tab.dart';
import 'package:elm_boutique/partner/partner_alert_cleanup.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order([Map<String, dynamic> extra = const {}]) => PartnerOrder.fromJson({
      'id': 'abcdef1234',
      'status': 'pending',
      'total': 6500,
      'amount_paid': 0,
      'customer_name': 'Awa',
      'delivery_type': 'delivery',
      'delivery_status': 'assigned',
      'delivery_failed_at': '2026-12-14T10:00:00Z',
      'delivery_failed_reason': 'absent',
      'delivery_failed_note': 'Repasser demain',
      'delivery_failed_count': 1,
      ...extra,
    });

String _plain(String s) => s.replaceAll(RegExp(r'[  ]'), ' ');

void main() {
  test('non livrée : statut jusqu’à la relance', () {
    expect(orderStatusOf(_order()).$1, 'Non livrée · à relancer');
    expect(deliveryFailedText(_order()), 'Client absent · Repasser demain');
    expect(orderStatusOf(_order({'delivery_failed_at': null})).$1, 'À livrer');
    expect(orderStatusOf(_order({'delivery_status': 'out_for_delivery'})).$1, 'À livrer · en route');
    expect(orderStatusOf(_order({'status': 'cancelled'})).$1, 'Annulée');
    expect(deliveryFailedText(_order({'delivery_failed_reason': null})), isNull);
  });

  test('boutons cachés sans la migration 218', () {
    expect(PartnerOrder.fromJson({'id': 'o', 'delivery_status': 'out_for_delivery'}).canReportDelivery, isFalse);
    expect(_order({'delivery_failed_at': null}).canReportDelivery, isTrue);
  });

  test('message « J’arrive » : montant seulement s’il est connu et dû', () {
    String text(PartnerOrder o) => _plain(arrivingWhatsAppMessage(o, shopName: 'Chez Awa', currency: 'XOF'));
    expect(text(_order()),
        'Bonjour Awa, j’arrive avec votre commande #ABCDEF12 de Chez Awa. Merci de préparer 6 500 FCFA.');
    expect(text(_order({'status': 'paid', 'amount_paid': 6500})), isNot(contains('préparer')));
    expect(text(_order({'delivery_fee_open': true})), isNot(contains('préparer')));
  });

  test('alerte « Non livrée » : gardée tant que la commande n’est pas repartie', () {
    expect(PartnerAlertTag.parse('shop-echec-o1')?.kind, PartnerAlertKind.shopFailure);
    const failed = {'delivery_failed_at': '2026-12-14T10:00:00Z'};
    expect(shopFailureAlertDone(_order(failed), missingIsDone: true), isFalse);
    // Relancée ou confiée à un autre livreur : toujours « assigned », échec effacé
    expect(shopFailureAlertDone(_order({'delivery_failed_at': null}), missingIsDone: true), isTrue);
    expect(shopFailureAlertDone(_order({'delivery_status': 'out_for_delivery'}), missingIsDone: true), isTrue);
    expect(shopFailureAlertDone(_order({'status': 'cancelled'}), missingIsDone: true), isTrue);
    expect(shopFailureAlertDone(null, missingIsDone: false), isFalse);
  });

  test('client : motif et « le livreur arrive »', () {
    final detail = BoutiqueOrderDetail.fromJson({'id': 'o', 'delivery_failed_reason': 'address'});
    expect(detail.deliveryFailedText, 'Le livreur n’a pas trouvé votre adresse.');
    expect(BoutiqueOrderDetail.fromJson({'id': 'o'}).deliveryFailedText, isNull);
    expect(BoutiqueOrderDetail.fromJson({'id': 'o', 'delivery_arriving': true}).deliveryArriving, isTrue);
  });

  testWidgets('motif obligatoire, précision facultative', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    ({String reason, String note})? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await askDeliveryFailure(context),
            child: const Text('ouvrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Signaler à la boutique'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.tap(find.text('Le client veut un autre moment'));
    await tester.enterText(find.byType(TextField), ' demain ');
    await tester.pump();
    await tester.tap(find.text('Signaler à la boutique'));
    await tester.pumpAndSettle();
    expect(result, (reason: 'postponed', note: 'demain'));
  });

  testWidgets('carte boutique : motif et tentatives', (tester) async {
    await tester.pumpWidget(MaterialApp(home: DeliveryFailedCard(order: _order({'delivery_failed_count': 2}))));
    expect(find.textContaining('2 tentatives'), findsOneWidget);
    expect(find.text('Client absent · Repasser demain'), findsOneWidget);
  });
}
