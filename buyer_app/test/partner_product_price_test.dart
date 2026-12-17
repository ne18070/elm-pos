import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prix partagé par la boutique : même règle que la vitrine', () {
    final product = PartnerProduct.fromJson({
      'id': 'p1',
      'name': 'T-shirt',
      'price': 5000,
      'is_active': true,
      'category': {'id': 'c1', 'name': 'Habits'},
      'variants': [
        {'id': 'm', 'name': 'M', 'price_modifier': 1000},
        {'id': 'xl', 'name': 'XL', 'price_modifier': 2500},
      ],
    });
    expect(product.price, 5000);
    expect(product.fromPrice, 6000);
    expect(product.priceVaries, isTrue);
    expect(product.variantCount, 2);
  });

  test('sans option : prix du produit, pas de « À partir de »', () {
    final product = PartnerProduct.fromJson({'id': 'p2', 'name': 'Savon', 'price': 500, 'variants': null});
    expect(product.fromPrice, 500);
    expect(product.priceVaries, isFalse);
  });
}
