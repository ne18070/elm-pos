import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/services/product_share.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const id = 'b9535994-970c-45e3-9f75-dd6f07ad3f84';

  BoutiqueInfo info(String? slug) => BoutiqueInfo.fromJson({
        'id': id,
        'name': 'Boutique Awa',
        'currency': 'XOF',
        'public_slug': slug,
      });

  test('les liens partagés utilisent le nom lisible de la boutique', () {
    expect(info('boutique-awa').publicRef, 'boutique-awa');
    expect(
      ProductShare.productUrl(info('boutique-awa').publicRef, 'p1'),
      'https://www.elm-app.click/boutique/boutique-awa?produit=p1',
    );
  });

  test('sans slug (ligne en cache plus ancienne) : l’id, jamais un nom deviné', () {
    expect(info(null).publicRef, id);
    expect(info('  ').publicRef, id);
  });
}
