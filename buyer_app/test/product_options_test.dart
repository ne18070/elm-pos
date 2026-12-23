import 'package:elm_boutique/partner/product_options.dart';
import 'package:flutter_test/flutter_test.dart';

/// Options d'un produit (tailles…) : même format `products.variants` que le web
void main() {
  test('prix vide = prix du produit, prix saisi = écart avec le produit', () {
    final options = [ProductOption(name: ' M '), ProductOption(name: 'XXL', price: '6 500')];
    final variants = variantsOf(options, 5000);
    expect(variants[0], {'id': options[0].id, 'name': 'M', 'price_modifier': 0, 'stock_consumption': 1});
    expect(variants[1]['price_modifier'], 1500);
  });

  test('une option du web garde ses autres champs et son prix final', () {
    final web = {'id': 'v1', 'name': 'XL', 'price_modifier': 500, 'sku': 'TS-XL', 'stock_consumption': 2};
    final option = ProductOption.fromVariant(web, 5000);
    expect(option.price.text, '5500');
    final out = variantsOf([option], 5000).single;
    expect(out, {'id': 'v1', 'name': 'XL', 'price_modifier': 500, 'sku': 'TS-XL', 'stock_consumption': 2});
    expect(sameVariants([web], [out]), isTrue);
  });

  test('option renommée ou retirée : à enregistrer', () {
    final web = [
      {'id': 'v1', 'name': 'M', 'price_modifier': 0},
      {'id': 'v2', 'name': 'L', 'price_modifier': 0},
    ];
    final options = [for (final v in web) ProductOption.fromVariant(v, 3000)];
    options[1].name.text = 'XL';
    expect(sameVariants(web, variantsOf(options, 3000)), isFalse);
    expect(sameVariants(web, variantsOf(options.take(1).toList(), 3000)), isFalse);
  });

  test('nom requis et sans doublon, prix positif', () {
    final options = [ProductOption(name: 'M'), ProductOption(name: 'm'), ProductOption()];
    expect(optionNameError(options, 0), isNull);
    expect(optionNameError(options, 1), isNotNull);
    expect(optionNameError(options, 2), isNotNull);
    expect(optionPriceError(''), isNull);
    expect(optionPriceError('2500'), isNull);
    expect(optionPriceError('-1'), isNotNull);
    expect(optionPriceError('abc'), isNotNull);
  });
}
