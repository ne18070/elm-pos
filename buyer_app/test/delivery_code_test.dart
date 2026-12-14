import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/partner/delivery_code_sheet.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MyOrder _order({String status = 'paid', String deliveryStatus = 'out_for_delivery', String? code}) => MyOrder(
      businessName: 'Awa Mode',
      createdAt: DateTime(2026),
      token: 't',
      source: 'boutique',
      status: status,
      deliveryType: 'delivery',
      deliveryStatus: deliveryStatus,
      deliveryCode: code,
      placedInApp: true,
    );

void main() {
  group('code gardé sur le téléphone', () {
    test('relu hors ligne, caché une fois livrée ou annulée', () {
      final saved = MyOrder.fromJson(Map<String, dynamic>.from(_order(code: '0471').toJson()));
      expect(saved.codeToShow, '0471');
      expect(saved.mergedWith(_order()).codeToShow, '0471');
      expect(saved.mergedWith(_order(deliveryStatus: 'delivered')).codeToShow, isNull);
      expect(saved.mergedWith(_order(status: 'cancelled')).codeToShow, isNull);
    });
  });

  group('saisie par le livreur', () {
    final calls = <(String?, String?)>[];
    bool? closedWith;

    Future<void> open(WidgetTester tester, List<HandoverResult> answers, {int left = 5}) async {
      calls.clear();
      closedWith = null;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              child: const Text('ouvrir'),
              onPressed: () async {
                closedWith = await showModalBottomSheet<bool>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => DeliveryCodeSheet(
                    attemptsLeft: left,
                    confirm: ({code, noCodeReason}) async {
                      calls.add((code, noCodeReason));
                      return answers.removeAt(0);
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ));
      await tester.tap(find.text('ouvrir'));
      await tester.pumpAndSettle();
    }

    testWidgets('mauvais code puis bon code', (tester) async {
      await open(tester, [
        const HandoverResult(done: false, wrongCode: true, attemptsLeft: 4),
        const HandoverResult(done: true),
      ]);
      await tester.enterText(find.byType(TextField), '1234');
      await tester.pump();
      await tester.tap(find.text('Valider la livraison'));
      await tester.pumpAndSettle();
      expect(find.text('Code incorrect. Encore 4 essais.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '0471');
      await tester.pump();
      await tester.tap(find.text('Valider la livraison'));
      await tester.pumpAndSettle();
      expect(closedWith, isTrue);
      expect(calls, [('1234', null), ('0471', null)]);
    });

    testWidgets('sans code : un motif', (tester) async {
      await open(tester, [const HandoverResult(done: true)]);
      await tester.tap(find.text('Le client n’a pas son code'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(noCodeReasons.first));
      await tester.pumpAndSettle();
      expect(closedWith, isTrue);
      expect(calls, [(null, noCodeReasons.first)]);
    });

    testWidgets('plus d’essai : motif seulement', (tester) async {
      await open(tester, [], left: 0);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Saisir le code'), findsNothing);
    });
  });
}
