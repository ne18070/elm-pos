import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/state/reorder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const encens = BoutiqueProduct(id: 'p1', name: 'Encens', price: 1000);
  const robe = BoutiqueProduct(
    id: 'p2',
    name: 'Robe',
    price: 15000,
    variants: [BoutiqueVariant(id: 'v1', name: 'M'), BoutiqueVariant(id: 'v2', name: 'L')],
  );
  final catalog = [encens, robe];

  test('par identifiant produit (et variante)', () {
    expect(matchReorderItem(const MyOrderItem(name: 'x', quantity: 1, total: 0, productId: 'p1'), catalog)?.product.id, 'p1');
    final r = matchReorderItem(
      const MyOrderItem(name: 'Robe — L', quantity: 1, total: 0, productId: 'p2', variantId: 'v2'),
      catalog,
    );
    expect(r?.variant?.id, 'v2');
  });

  test('variante retirée ou à choisir : pas de devinette', () {
    expect(matchReorderItem(const MyOrderItem(name: 'Robe', quantity: 1, total: 0, productId: 'p2', variantId: 'v9'), catalog), isNull);
    expect(matchReorderItem(const MyOrderItem(name: 'Robe', quantity: 1, total: 0, productId: 'p2'), catalog), isNull);
  });

  test('sans identifiant : par nom, y compris « Produit — Variante »', () {
    expect(matchReorderItem(const MyOrderItem(name: ' encens ', quantity: 2, total: 0), catalog)?.product.id, 'p1');
    expect(matchReorderItem(const MyOrderItem(name: 'Robe — M', quantity: 1, total: 0), catalog)?.variant?.id, 'v1');
    expect(matchReorderItem(const MyOrderItem(name: 'Savon', quantity: 1, total: 0), catalog), isNull);
  });

  test('le détail relu par jeton ne fait pas perdre les identifiants produit', () {
    final local = MyOrder(
      token: 't',
      businessName: 'B',
      createdAt: DateTime(2026),
      placedInApp: true,
      items: const [MyOrderItem(name: 'Encens', quantity: 1, total: 1000, productId: 'p1')],
    );
    final merged = local.mergedWith(
      MyOrder(
        businessName: 'B',
        createdAt: DateTime(2026),
        status: 'paid',
        items: const [MyOrderItem(name: 'Encens', quantity: 1, total: 1000)],
      ),
    );
    expect(merged.items.single.productId, 'p1');
    expect(merged.status, 'paid');
  });
}
