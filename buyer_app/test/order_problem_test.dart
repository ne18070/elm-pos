import 'package:elm_boutique/models/order_problem.dart';
import 'package:elm_boutique/partner/order_problems.dart';
import 'package:elm_boutique/partner/partner_alert_cleanup.dart';
import 'package:elm_boutique/widgets/order_problem_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

OrderProblem _problem([Map<String, dynamic> extra = const {}]) => OrderProblem.fromJson({
      'order_id': 'o1',
      'reason': 'late',
      'status': 'open',
      'with_elm': false,
      'reply_by': '2026-12-22T10:00:00Z',
      ...extra,
    });

Future<void> _show(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );

OrderProblemSection _section(
  OrderProblemState state, {
  Future<void> Function(OrderProblemReason, String?)? onReport,
  Future<void> Function(bool, String?)? onConfirm,
}) =>
    OrderProblemSection(
      state: state,
      businessName: 'Chez Awa',
      onReport: onReport ?? (_, __) async {},
      onConfirm: onConfirm ?? (_, __) async {},
    );

void main() {
  test('lecture : motif inconnu ignoré, statut inconnu sans action', () {
    final state = OrderProblemState.fromJson({
      'reasons': ['late', 'futur'],
      'problem': null,
    });
    expect(state.reasons, [OrderProblemReason.late]);
    expect(state.problem, isNull);
    final odd = _problem({'status': 'futur'});
    expect(odd.isActive, isFalse);
    expect(odd.awaitsShop, isFalse);
  });

  test('le client sait qui doit agir', () {
    expect(orderProblemClientText(_problem(), 'Chez Awa').$1, 'Problème envoyé à la boutique');
    expect(orderProblemClientText(_problem({'with_elm': true}), 'Chez Awa').$1, contains('ELM'));
    expect(
      orderProblemClientText(_problem({'status': 'closed', 'elm_message': 'Remboursé'}), 'Chez Awa').$2,
      'Remboursé',
    );
  });

  test('alerte reconnue par son tag', () {
    final tag = PartnerAlertTag.parse(PartnerAlertTag.problemTag('o1'));
    expect(tag?.kind, PartnerAlertKind.shopProblem);
    expect(tag?.id, 'o1');
  });

  testWidgets('client : signaler, le refus reste lisible dans la feuille', (tester) async {
    var refuse = true;
    OrderProblemReason? sent;
    await _show(
      tester,
      _section(
        const OrderProblemState(reasons: [OrderProblemReason.notReceived, OrderProblemReason.wrongItem]),
        onReport: (reason, _) async {
          if (refuse) throw const OrderProblemException('Refus du serveur');
          sent = reason;
        },
      ),
    );
    await tester.tap(find.text('J’ai un problème avec cette commande'));
    await tester.pumpAndSettle();
    final send = find.widgetWithText(FilledButton, 'Envoyer');
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tester.tap(find.text(OrderProblemReason.wrongItem.label));
    await tester.pump();
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(find.text('Refus du serveur'), findsOneWidget);
    refuse = false;
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(sent, OrderProblemReason.wrongItem);
    expect(send, findsNothing);
  });

  testWidgets('client : confirmer ou contester la réponse', (tester) async {
    final calls = <bool>[];
    await _show(
      tester,
      _section(
        OrderProblemState(
          problem: _problem({
            'status': 'answered',
            'shop_answer': 'redeliver',
            'shop_message': 'Demain 10 h',
            'can_dispute': true,
          }),
        ),
        onConfirm: (solved, _) async => calls.add(solved),
      ),
    );
    expect(find.text('« Demain 10 h »'), findsOneWidget);
    await tester.tap(find.text('Toujours pas réglé'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prévenir ELM'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('C’est réglé'));
    await tester.pump();
    expect(calls, [false, true]);
  });

  testWidgets('boutique : « C’est réglé » demande une explication', (tester) async {
    (OrderProblemAnswer, String?)? sent;
    await _show(tester, OrderProblemReplySheet(onSubmit: (a, m) async => sent = (a, m)));
    await tester.tap(find.text(OrderProblemAnswer.resolved.label));
    await tester.pump();
    final send = find.widgetWithText(FilledButton, 'Envoyer la réponse');
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pump();
    expect(sent, isNull);
    expect(find.textContaining('Expliquez au client'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Article échangé');
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pump();
    expect(sent, (OrderProblemAnswer.resolved, 'Article échangé'));
  });

  testWidgets('boutique : le bouton Répondre disparaît une fois la réponse donnée', (tester) async {
    await _show(tester, OrderProblemCard(problem: _problem(), onReply: () {}));
    expect(find.text('Répondre au client'), findsOneWidget);
    await _show(
      tester,
      OrderProblemCard(problem: _problem({'status': 'answered', 'shop_answer': 'refunded'}), onReply: () {}),
    );
    expect(find.text('Répondre au client'), findsNothing);
  });
}
