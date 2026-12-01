import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('catégories les plus fournies d’abord, 3 au plus', () {
    final names = ['Soins', 'Coiffure', 'Coiffure', 'Barbe', 'Coiffure', 'Soins', 'Ongles'];
    expect(topCategoryNames(names), ['Coiffure', 'Soins', 'Barbe']);
  });

  test('ignore les produits sans catégorie et les libellés vides', () {
    expect(topCategoryNames([null, '  ', 'Pneus', null]), ['Pneus']);
    expect(topCategoryNames(const []), isEmpty);
  });
}
