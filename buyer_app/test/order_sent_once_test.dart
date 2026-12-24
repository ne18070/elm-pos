import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/screens/order_detail_screen.dart';
import 'package:elm_boutique/screens/sms_code_screen.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

MyOrder _order({bool? ownLivreur, String? payment}) => MyOrder(
      token: 't1',
      businessName: 'Boutique',
      createdAt: DateTime(2026, 12, 1),
      status: 'pending',
      source: 'boutique',
      deliveryType: 'delivery',
      ownLivreur: ownLivreur,
      paymentMethod: payment,
    );

void main() {
  group('identifiant d’envoi', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    final now = DateTime(2026, 12, 21, 10);

    test('gardé d’un essai à l’autre, même app relancée ; propre à chaque boutique', () async {
      final id = await LocalStore().orderRequestId('b1', now: now);
      expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(await LocalStore().orderRequestId('b1', now: now.add(const Duration(minutes: 59))), id);
      expect(await LocalStore().orderRequestId('b2', now: now), isNot(id));
    });

    test('nouveau après la réponse du serveur, ou une heure plus tard', () async {
      final store = LocalStore();
      final first = await store.orderRequestId('b1', now: now);
      await store.clearOrderRequest('b1');
      final second = await store.orderRequestId('b1', now: now);
      expect(second, isNot(first));
      expect(await store.orderRequestId('b1', now: now.add(const Duration(hours: 2))), isNot(second));
    });
  });

  group('son propre livreur : payé avant la livraison', () {
    test('jamais « à la livraison »', () {
      for (final method in PaymentMethod.values) {
        final hint = method.hint(isDelivery: true, ownLivreur: true);
        expect(hint, contains('avant la livraison'));
        expect(hint, isNot(contains('à la livraison')));
      }
      expect(PaymentMethod.mobileMoney.hint(isDelivery: true), contains('à la livraison'));
    });

    test('gardé sur le téléphone, le serveur a le dernier mot', () {
      final saved = MyOrder.fromJson(_order(ownLivreur: true).toJson());
      expect(saved.ownLivreur, isTrue);
      expect(saved.mergedWith(_order()).ownLivreur, isTrue);
      // La boutique livre finalement avec ses livreurs
      expect(saved.mergedWith(_order(ownLivreur: false)).ownLivreur, isFalse);
    });

    testWidgets('dit dans le détail, même sans moyen de paiement connu', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: OrderStageCard(order: _order(ownLivreur: true)))));
      expect(find.textContaining('avant la livraison'), findsOneWidget);
    });
  });

  group('numéro sur l’écran du code', () {
    Future<void> open(WidgetTester tester, Future<void> Function(String)? onPhoneChanged) => tester.pumpWidget(
          MaterialApp(
            home: SmsCodeScreen<bool>(
              title: 'Vérifier',
              intro: 'Intro',
              phone: '+221770000000',
              onCode: (_, __) async => true,
              onPhoneChanged: onPhoneChanged,
            ),
          ),
        );

    bool? enabled(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).enabled;

    testWidgets('imposé sans correction possible', (tester) async {
      await open(tester, null);
      expect(enabled(tester), isFalse);
    });

    testWidgets('corrigé avant l’envoi ; un numéro incomplet ne change rien', (tester) async {
      final changes = <String>[];
      await open(tester, (phone) async {
        changes.add(phone);
        throw Exception('arrêt avant l’envoi du SMS');
      });
      expect(enabled(tester), isTrue);
      await tester.enterText(find.byType(TextField), '77 12');
      await tester.tap(find.text('Recevoir un code par SMS'));
      await tester.pump();
      expect(changes, isEmpty);
      expect(find.textContaining('Numéro incomplet'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '77 123 45 67');
      await tester.tap(find.text('Recevoir un code par SMS'));
      await tester.pump();
      expect(changes, isEmpty, reason: 'numéro d’exemple refusé');
      expect(find.text(examplePhoneMessage), findsOneWidget);
      await tester.enterText(find.byType(TextField), '77 654 32 10');
      await tester.tap(find.text('Recevoir un code par SMS'));
      await tester.pump();
      expect(changes, hasLength(1));
      expect(changes.single.replaceAll(' ', ''), '+221776543210');
    });
  });
}
