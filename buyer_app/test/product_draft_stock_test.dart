import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ProductDraft.toJson', () {
    test('stock non changé : pas envoyé, les ventes faites entre-temps restent', () {
      const draft = ProductDraft(name: 'Savon', price: 500, trackStock: true);
      final json = draft.toJson();
      expect(json.containsKey('stock'), isFalse);
      expect(json['track_stock'], isTrue);
    });

    test('stock changé par la boutique : envoyé', () {
      const draft = ProductDraft(name: 'Savon', price: 500, trackStock: true, stock: 0);
      expect(draft.toJson()['stock'], 0);
    });
  });

  test('withStock ne change que le stock', () {
    const product = PartnerProduct(
      id: 'p1',
      name: 'Savon',
      price: 500,
      isActive: true,
      categoryId: 'c1',
      trackStock: true,
      stock: 10,
      variants: [
        {'id': 'v1', 'name': 'M', 'price_modifier': 0},
        {'id': 'v2', 'name': 'L', 'price_modifier': -100},
      ],
      fromPrice: 400,
      priceVaries: true,
    );
    final updated = product.withStock(7);
    expect(updated.stock, 7);
    expect(updated.id, 'p1');
    expect(updated.trackStock, isTrue);
    expect(updated.categoryId, 'c1');
    expect(updated.variantCount, 2);
    expect(updated.fromPrice, 400);
    expect(updated.priceVaries, isTrue);
  });

  test('StockChanged donne le stock actuel dans le message', () {
    final e = StockChanged(7);
    expect(e.current, 7);
    expect(e.message, contains('maintenant de 7'));
    expect(e, isA<PartnerException>());
  });
}
