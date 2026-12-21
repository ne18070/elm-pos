import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/state/cart.dart';
import 'package:flutter_test/flutter_test.dart';

BoutiqueProduct _product(String id, num price, {num modifier = 500}) => BoutiqueProduct.fromJson({
      'id': id,
      'name': 'Article $id',
      'price': price,
      'track_stock': false,
      'variants': [
        {'id': 'v1', 'name': 'Grand', 'price_modifier': modifier},
      ],
    });

void main() {
  test('prix relus dans la boutique, quantités gardées', () {
    final cart = Cart();
    final a = _product('a', 10000);
    cart
      ..add(a)
      ..add(a)
      ..add(a, a.variants.single)
      ..add(_product('b', 2000));
    expect(cart.total, 32500);

    final changes = cart.refresh([_product('a', 9500, modifier: 1000)]);
    expect(changes, [
      (name: 'Article a', before: 10000.0, after: 9500.0),
      // 10 500 avant comme après : rien à dire
    ]);
    expect(priceChangeLines(changes, 'XOF').replaceAll(RegExp(r'\s'), ' '), matches(r'^Article a : 10 000 .* → 9 500 '));
    expect(cart.refresh([_product('a', 9500, modifier: 1000)]), isEmpty);

    // 2 × 9 500 + 10 500 ; « b » n'est plus en vente : gardé, le serveur le refusera
    expect(cart.total, 2 * 9500 + 10500 + 2000);
    expect(cart.count, 4);
  });

  test('ligne retirée remise à sa place par « Annuler »', () {
    final cart = Cart();
    cart
      ..add(_product('a', 1000))
      ..add(_product('b', 2000))
      ..add(_product('c', 3000));
    final removed = cart.lines[1];
    cart.decrement(removed.key);
    expect(cart.lines.map((l) => l.productId), ['a', 'c']);

    cart.reinsert(removed, 1);
    expect(cart.lines.map((l) => l.productId), ['a', 'b', 'c']);

    // Déjà revenue : pas de doublon
    cart.reinsert(removed, 0);
    expect(cart.count, 3);
  });
}
