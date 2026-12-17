import 'dart:convert';

import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:elm_boutique/models/service.dart';
import 'package:elm_boutique/state/cart.dart';
import 'package:elm_boutique/state/service_cart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

BoutiqueProduct _product(String id, num price, {int? stock, bool variants = false}) => BoutiqueProduct.fromJson({
      'id': id,
      'name': 'Article $id',
      'price': price,
      'track_stock': stock != null,
      'stock': stock,
      'variants': variants
          ? [
              {'id': 'v1', 'name': 'Grand', 'price_modifier': 500},
            ]
          : <Object>[],
    });

const _coupe = ServiceItem(id: 's1', name: 'Coupe', price: 3000);
const _barbe = ServiceItem(id: 's2', name: 'Barbe', price: 1500);

void main() {
  late LocalStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = LocalStore();
  });

  group('LocalStore — paniers gardés', () {
    test('gardé par établissement et par vitrine, vide = retiré', () async {
      await store.saveCart('b1', VisitKind.boutique, const [SavedCartLine(itemId: 'a', quantity: 2, name: 'A')]);
      await store.saveCart('b1', VisitKind.service, const [SavedCartLine(itemId: 's1', quantity: 1)]);

      final boutique = await store.savedCart('b1', VisitKind.boutique);
      expect(boutique.single.itemId, 'a');
      expect(boutique.single.quantity, 2);
      expect(boutique.single.name, 'A');
      expect((await store.savedCart('b1', VisitKind.service)).single.itemId, 's1');
      expect(await store.savedCart('b2', VisitKind.boutique), isEmpty);

      await store.saveCart('b1', VisitKind.boutique, const []);
      expect(await store.savedCart('b1', VisitKind.boutique), isEmpty);
      expect(await store.savedCart('b1', VisitKind.service), hasLength(1));
    });

    test('oublié après 30 jours, ou illisible', () async {
      final old = DateTime.now().subtract(const Duration(days: 31)).toIso8601String();
      SharedPreferences.setMockInitialValues({
        'cart_boutique_b1': jsonEncode({
          'saved_at': old,
          'lines': [
            {'item_id': 'a', 'quantity': 1},
          ],
        }),
        'cart_boutique_b2': 'pas du json',
      });
      expect(await store.savedCart('b1', VisitKind.boutique), isEmpty);
      expect(await store.savedCart('b2', VisitKind.boutique), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('cart_boutique_b1'), isNull);
      expect(prefs.getString('cart_boutique_b2'), isNull);
    });

    test('lignes invalides ignorées', () {
      expect(SavedCartLine.fromJson({'item_id': 'a', 'quantity': 0}), isNull);
      expect(SavedCartLine.fromJson({'quantity': 2}), isNull);
      expect(SavedCartLine.fromJson('a'), isNull);
    });
  });

  group('Cart — remise du panier gardé', () {
    test('aller-retour : prix du catalogue actuel, quantités gardées', () {
      final a = _product('a', 1000, variants: true);
      final b = _product('b', 2000);
      final before = Cart()
        ..add(a, a.variants.single)
        ..add(b)
        ..add(b);
      final saved = before.toSaved();

      final after = Cart();
      final missing = after.restore(saved, [_product('a', 1200, variants: true), _product('b', 2500)]);
      expect(missing, isEmpty);
      expect(after.count, 3);
      expect(after.total, 1700 + 2 * 2500);
    });

    test('article retiré, option disparue, stock réduit : signalés', () {
      final cart = Cart();
      final missing = cart.restore(
        const [
          SavedCartLine(itemId: 'gone', quantity: 1, name: 'Ancien'),
          SavedCartLine(itemId: 'a', variantId: 'old', quantity: 1, name: 'A — Petit'),
          SavedCartLine(itemId: 'b', quantity: 5, name: 'B'),
        ],
        [_product('a', 1000, variants: true), _product('b', 2000, stock: 2)],
      );
      // Stock de 2 : 2 remis sur 5
      expect(cart.count, 2);
      expect(missing.map((m) => m.name), ['Ancien', 'A — Petit', 'B']);
      expect(cartRestoreMessage(missing), 'Votre panier a été retrouvé · plus disponible : Ancien, A — Petit…');
      expect(cartRestoreMessage(const []), isNull);
    });

    test('produit devenu à options : pas remis sans option choisie', () {
      final cart = Cart();
      final missing = cart.restore(
        const [SavedCartLine(itemId: 'a', quantity: 1, name: 'A')],
        [_product('a', 1000, variants: true)],
      );
      expect(cart.isEmpty, isTrue);
      expect(missing, hasLength(1));
    });

    test('remis par-dessus un panier déjà commencé : quantités additionnées', () {
      final b = _product('b', 2000);
      final cart = Cart()..add(b);
      cart.restore(const [SavedCartLine(itemId: 'b', quantity: 2)], [b]);
      expect(cart.count, 3);
    });
  });

  group('ServiceCart — demande gardée', () {
    test('aller-retour, prestation retirée signalée', () {
      final before = ServiceCart()
        ..add(_coupe)
        ..add(_coupe)
        ..add(_barbe);
      final saved = before.toSaved();

      final after = ServiceCart();
      final missing = after.restore(saved, const [ServiceItem(id: 's1', name: 'Coupe', price: 3500)]);
      expect(after.count, 2);
      expect(after.total, 7000);
      expect(missing.single.name, 'Barbe');
      expect(cartRestoreMessage(missing, request: true), 'Votre demande a été retrouvée · plus proposé : Barbe');
    });

    test('refresh : prix relus, quantités gardées', () {
      final cart = ServiceCart()
        ..add(_coupe)
        ..add(_coupe);
      cart.refresh(const [ServiceItem(id: 's1', name: 'Coupe', price: 4000)]);
      expect(cart.total, 8000);
    });
  });
}
