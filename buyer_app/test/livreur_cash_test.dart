import 'package:elm_boutique/partner/livreur_cash.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final cash = LivreurCash.fromJson({
    'livreur_id': 'l1',
    'name': 'Modou',
    'balance': 10000,
    'entries': [
      {'kind': 'corrected', 'amount': 500, 'note': 'Essence', 'created_at': '2026-12-14T12:00:00Z'},
      {'kind': 'remitted', 'amount': 2000, 'actor_name': 'Awa', 'created_at': '2026-12-14T11:00:00Z'},
      {'kind': 'collected', 'amount': 12500, 'order_label': '#ABCDEF12 · Fatou', 'created_at': '2026-12-14T10:00:00Z'},
    ],
  });

  test('mouvements lisibles', () {
    expect(cash.entries.map((e) => e.label), [
      'Corrigé · Essence',
      'Remis à la boutique · reçu par Awa',
      'Encaissé · #ABCDEF12 · Fatou',
    ]);
  });

  test('déclaré hors espèces : pas dû, requalifiable par la boutique (migration 220)', () {
    final e = LivreurCashEntry.fromJson({
      'id': 7, 'kind': 'declared', 'amount': 8000, 'note': 'Mobile money', 'order_label': '#ABCDEF12',
      'requalifiable': true, 'created_at': '2026-12-14T10:00:00Z',
    });
    expect((e.id, e.label, e.sign, e.requalifiable), (7, 'Déclaré : mobile money · #ABCDEF12', '', true));
    expect(cash.entries.map((e) => e.sign), ['− ', '− ', '+ ']);
    expect(cash.entries.any((e) => e.requalifiable), isFalse);
  });

  test('frais de livraison gardés par le livreur (migration 229)', () {
    final owed = LivreurCash.fromJson({
      'livreur_id': 'l1',
      'balance': -200,
      'entries': [
        {'kind': 'paid', 'method': 'cash', 'amount': 100, 'note': 'Payé au livreur', 'actor_name': 'Awa'},
        {'kind': 'paid', 'method': 'mobile_money', 'amount': 100},
        {'kind': 'fee', 'amount': 200, 'note': 'Frais de livraison gardés', 'order_label': '#ABCDEF12 · Fatou'},
      ],
    });
    expect((owed.toPay, owed.due, owed.keepsFees, owed.accountTitle), (true, 200.0, true, 'Argent à recevoir'));
    expect(owed.entries.map((e) => '${e.sign}${e.label}'), [
      '+ Payé au livreur en espèces · par Awa',
      '+ Payé au livreur en mobile money',
      '− Frais de livraison gardés · #ABCDEF12 · Fatou',
    ]);
    expect((cash.toPay, cash.due, cash.keepsFees, cash.accountTitle), (false, 10000.0, false, 'Argent à remettre'));
  });

  testWidgets('payer le livreur : tout par défaut, jamais plus que dû', (tester) async {
    ({double amount, String method})? result;
    const owed = LivreurCash(livreurId: 'l1', name: 'Modou', balance: -200);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showDialog(
            context: context,
            builder: (_) => const PayLivreurDialog(cash: owed, currency: 'XOF'),
          ),
          child: const Text('ouvrir'),
        ),
      ),
    ));
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '201');
    await tester.pump();
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    await tester.enterText(find.byType(TextField), '150');
    await tester.tap(find.text('Mobile money'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(result, (amount: 150.0, method: 'mobile_money'));
  });

  Future<({double amount, String? reason})?> settle(
    WidgetTester tester, {
    String? amount,
    bool correction = false,
    String? reason,
  }) async {
    ({double amount, String? reason})? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showDialog(
            context: context,
            builder: (_) => SettleLivreurCashDialog(cash: cash, currency: 'XOF'),
          ),
          child: const Text('ouvrir'),
        ),
      ),
    ));
    await tester.tap(find.text('ouvrir'));
    await tester.pumpAndSettle();
    if (amount != null) await tester.enterText(find.byType(TextField).first, amount);
    if (correction) await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    if (reason != null) await tester.enterText(find.byType(TextField).last, reason);
    await tester.pump();
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('tout reçu par défaut', (tester) async {
    expect(await settle(tester), (amount: 10000.0, reason: null));
  });

  testWidgets('remise partielle', (tester) async {
    expect(await settle(tester, amount: '4 000'), (amount: 4000.0, reason: null));
  });

  testWidgets('plus que dû : refusé', (tester) async {
    expect(await settle(tester, amount: '10001'), isNull);
  });

  testWidgets('correction : motif obligatoire', (tester) async {
    expect(await settle(tester, correction: true), isNull);
  });

  testWidgets('correction motivée', (tester) async {
    expect(await settle(tester, amount: '500', correction: true, reason: 'Essence'), (amount: 500.0, reason: 'Essence'));
  });
}
