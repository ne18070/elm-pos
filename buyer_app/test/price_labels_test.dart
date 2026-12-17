import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/service.dart';
import 'package:elm_boutique/state/service_cart.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

BoutiqueProduct _product(num price, List<Map<String, Object?>> variants, {int? stock}) => BoutiqueProduct.fromJson({
      'id': 'p',
      'name': 'T-shirt',
      'price': price,
      'track_stock': stock != null,
      'stock': stock,
      'variants': variants,
    });

const _coupe = ServiceItem(id: 's1', name: 'Coupe', price: 3000);
const _diagnostic = ServiceItem(id: 's2', name: 'Diagnostic', price: 0);

void main() {
  group('Produits à options : « À partir de »', () {
    test('sans option : le prix du produit', () {
      final p = _product(5000, const []);
      expect(p.fromPrice, 5000);
      expect(p.priceVaries, isFalse);
    });

    test('toutes les options plus chères : le prix de la moins chère, pas le prix de base', () {
      final p = _product(5000, const [
        {'id': 'm', 'name': 'M', 'price_modifier': 1000},
        {'id': 'xl', 'name': 'XL', 'price_modifier': 2500},
      ]);
      expect(p.fromPrice, 6000);
      expect(p.priceVaries, isTrue);
    });

    test('options au même prix : pas de « À partir de »', () {
      final p = _product(5000, const [
        {'id': 'r', 'name': 'Rouge', 'price_modifier': 500},
        {'id': 'b', 'name': 'Bleu', 'price_modifier': 500},
      ]);
      expect(p.fromPrice, 5500);
      expect(p.priceVaries, isFalse);
    });

    test('option la moins chère épuisée : prix de la moins chère encore disponible', () {
      final p = _product(5000, const [
        {'id': 's', 'name': 'S', 'price_modifier': 0, 'stock': 0},
        {'id': 'l', 'name': 'L', 'price_modifier': 1500},
      ], stock: 10);
      expect(p.fromPrice, 6500);
    });
  });

  group('Prestations sur devis', () {
    final fcfa = formatCurrency(3000, 'XOF');

    test('prix 0 = « Prix sur devis »', () {
      expect(_diagnostic.onQuote, isTrue);
      expect(_diagnostic.priceLabel('XOF'), 'Prix sur devis');
      expect(_coupe.priceLabel('XOF'), fcfa);
      expect(serviceLineLabel(_diagnostic, 0, 'XOF'), 'Sur devis');
    });

    test('total : complet, partiel ou entièrement sur devis', () {
      final cart = ServiceCart()..add(_coupe);
      expect(cart.hasQuoteItems, isFalse);
      expect(serviceTotalLabel(cart.total, 'XOF', hasQuote: cart.hasQuoteItems), fcfa);

      cart.add(_diagnostic);
      expect(serviceTotalLabel(cart.total, 'XOF', hasQuote: cart.hasQuoteItems), '$fcfa + devis');

      cart.decrement(_coupe);
      expect(serviceTotalLabel(cart.total, 'XOF', hasQuote: cart.hasQuoteItems), 'Sur devis');
    });
  });
}
