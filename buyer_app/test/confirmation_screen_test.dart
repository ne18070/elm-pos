import 'dart:async';

import 'package:elm_boutique/data/boutique_repository.dart';
import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/screens/confirmation_screen.dart';
import 'package:elm_boutique/screens/order_detail_screen.dart';
import 'package:elm_boutique/services/push_service.dart';
import 'package:elm_boutique/widgets/delivery_code_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _info = BoutiqueInfo(id: 'b', name: 'Chez Awa', currency: 'XOF', phone: '+221 77 000 00 00');

/// Ce que l'écran de commande transmet ; [alreadySent] : sans ce que le client vient de saisir
MyOrder _sent({String delivery = 'delivery', String payment = 'cash', bool ownLivreur = false, bool alreadySent = false}) =>
    MyOrder(
      token: 't',
      businessId: 'b',
      businessName: 'Chez Awa',
      createdAt: DateTime(2026, 12, 21),
      total: alreadySent ? null : 6500,
      status: 'pending',
      source: 'boutique',
      deliveryType: alreadySent ? null : delivery,
      items: alreadySent ? const [] : const [MyOrderItem(name: 'Savon', quantity: 2, total: 5000, productId: 'p1')],
      placedInApp: true,
      paymentMethod: alreadySent ? null : payment,
      ownLivreur: alreadySent ? null : ownLivreur,
    );

BoutiqueOrderDetail _detail({String status = 'pending', String payment = 'cash', bool ownLivreur = false}) =>
    BoutiqueOrderDetail.fromJson({
      'id': 'a3f9c2e1-5b7d-4e2a-9c1f-2d8e6b4a7c90',
      'status': status,
      'total': 6500,
      'delivery_fee': 1500,
      'delivery_type': 'delivery',
      'delivery_address': 'Sacré-Cœur 3',
      'delivery_code': '0471',
      'customer_name': 'Awa',
      'payment_method': payment,
      'own_livreur': ownLivreur,
      'items': [
        {'name': 'Savon', 'price': 2500, 'quantity': 2, 'total': 5000},
      ],
    });

/// Chaque lecture du détail attend la réponse donnée par le test
class _Orders extends BoutiqueRepository {
  _Orders() : super(SupabaseClient('https://x.test', 'k'));

  final reads = <Completer<BoutiqueOrderDetail?>>[];

  @override
  Future<BoutiqueOrderDetail?> order(String token) {
    reads.add(Completer());
    return reads.last.future;
  }

  @override
  Future<BoutiqueInfo?> findBoutique(String rawRef) async => _info;
}

/// Montant sans espaces insécables
Finder _text(String text) => find.byWidgetPredicate(
      (w) => w is Text && (w.data ?? '').replaceAll(RegExp('[\u202F\u00A0]'), ' ') == text,
    );

void main() {
  late _Orders orders;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    orders = _Orders();
    PushService.instance = PushService(orders, LocalStore(), GlobalKey());
  });

  /// Petit téléphone par défaut ; [height] plus grand pour voir toute la page d'un coup
  Future<void> open(
    WidgetTester tester,
    MyOrder order, {
    bool alreadySent = false,
    double textScale = 1,
    double height = 640,
  }) async {
    tester.view
      ..physicalSize = Size(360, height) * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await LocalStore().saveMyOrder(order);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: ConfirmationScreen(
          order: order,
          customerName: 'Awa',
          info: _info,
          repository: orders,
          store: LocalStore(),
          alreadySent: alreadySent,
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> answer(WidgetTester tester, BoutiqueOrderDetail? detail) async {
    orders.reads.last.complete(detail);
    await tester.pumpAndSettle();
  }

  Future<void> cut(WidgetTester tester) async {
    orders.reads.last.completeError(Exception('réseau'));
    await tester.pumpAndSettle();
  }

  testWidgets('tout de suite, sans attendre le réseau : comment régler et le suivi', (tester) async {
    await open(tester, _sent());
    expect(find.text('Merci Awa !'), findsOneWidget);
    expect(find.text('À régler à la livraison').hitTestable(), findsOneWidget);
    expect(_text('6 500 FCFA').hitTestable(), findsOneWidget);
    expect(find.text('Suivre ma commande').hitTestable(), findsOneWidget);
    expect(find.byType(DeliveryCodeCard), findsNothing);
    await answer(tester, _detail());
  });

  testWidgets('détail lu : la consigne de paiement reste au-dessus du code et du récapitulatif', (tester) async {
    await open(tester, _sent(), height: 1800);
    final payment = tester.getTopLeft(find.text('À régler à la livraison'));
    await answer(tester, _detail());
    // Elle n'a pas bougé pendant que le client la lisait
    expect(tester.getTopLeft(find.text('À régler à la livraison')), payment);
    expect(payment.dy, lessThan(tester.getTopLeft(find.byType(DeliveryCodeCard)).dy));
    expect(find.text('n° A3F9C2E1'), findsOneWidget);
    // Code lisible sans réseau, même si le suivi n'est jamais ouvert ; articles gardés
    // avec leur identifiant (« Commander à nouveau »)
    final kept = (await LocalStore().myOrders()).single;
    expect(kept.codeToShow, '0471');
    expect(kept.items.single.productId, 'p1');
  });

  testWidgets('réseau coupé : toujours une confirmation, « Réessayer » suffit', (tester) async {
    await open(tester, _sent(), height: 1800);
    await cut(tester);
    expect(find.text('À régler à la livraison'), findsOneWidget);
    expect(find.textContaining('a bien reçu votre commande'), findsOneWidget);
    expect(find.textContaining('pour voir votre code de livraison'), findsOneWidget);
    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    await answer(tester, _detail());
    expect(find.text('0471'), findsOneWidget);
    expect(find.text('Réessayer'), findsNothing);
  });

  for (final alreadySent in [false, true]) {
    testWidgets('réseau coupé : « Suivre ma commande » ouvre le suivi (déjà envoyée : $alreadySent)', (tester) async {
      await open(tester, _sent(alreadySent: alreadySent), alreadySent: alreadySent);
      await cut(tester);
      await tester.tap(find.text('Suivre ma commande'));
      // Pas pumpAndSettle : le suivi montre un indicateur tant qu'il relit la commande
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final tracking = tester.widget<OrderDetailScreen>(find.byType(OrderDetailScreen));
      expect(tracking.order.token, 't');
      expect(find.byType(ConfirmationScreen), findsNothing);
      // Le suivi relit la commande lui-même
      expect(orders.reads, hasLength(2));
      await answer(tester, _detail());
      expect(find.text('0471'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('déjà envoyée puis modifiée : la consigne vient de la boutique, jamais du formulaire', (tester) async {
    await open(tester, _sent(alreadySent: true), alreadySent: true);
    expect(find.textContaining('À régler'), findsNothing);
    expect(find.textContaining('Votre premier envoi était bien arrivé'), findsOneWidget);
    await answer(tester, _detail(payment: 'mobile_money'));
    expect(find.text('À régler à la livraison'), findsOneWidget);
    expect(find.textContaining('Préparez votre Mobile Money'), findsOneWidget);
  });

  for (final status in ['paid', 'cancelled']) {
    testWidgets('première version déjà « $status » : plus rien à régler', (tester) async {
      await open(tester, _sent(alreadySent: true), alreadySent: true, height: 1800);
      await answer(tester, _detail(status: status));
      expect(find.textContaining('À régler'), findsNothing);
      expect(find.text('Statut'), findsOneWidget);
    });
  }

  testWidgets('son propre livreur : payé avant, la boutique joignable juste dessous', (tester) async {
    await open(tester, _sent(payment: 'mobile_money', ownLivreur: true), height: 1800);
    await answer(tester, _detail(payment: 'mobile_money', ownLivreur: true));
    expect(find.text('À régler avant la livraison'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Appeler')).dy,
      lessThan(tester.getTopLeft(find.byType(DeliveryCodeCard)).dy),
    );
  });

  test('titre de la consigne : jamais « à la livraison » pour son propre livreur', () {
    for (final method in PaymentMethod.values) {
      expect(method.title(isDelivery: true, ownLivreur: true), 'À régler avant la livraison');
    }
    expect(PaymentMethod.cash.title(isDelivery: false), 'À régler en boutique');
    expect(PaymentMethod.paymentLink.title(isDelivery: true), 'À régler avec le lien de paiement');
  });

  testWidgets('texte très agrandi : rien ne déborde', (tester) async {
    await open(tester, _sent(), textScale: 2);
    await answer(tester, _detail());
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Suivre ma commande').hitTestable(), findsOneWidget);
  });
}
