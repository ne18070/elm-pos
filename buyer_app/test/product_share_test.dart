import 'package:elm_boutique/services/product_share.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('texte : nom en gras, prix, description, boutique et lien', () {
    final text = ProductShare.buildText(
      name: ' Robe wax ',
      price: 15000,
      currency: 'XOF',
      description: 'Taille unique, coton.',
      shopName: 'Chez Awa',
      shopUrl: 'https://www.elm-app.click/boutique/chez-awa',
    );
    expect(
      text,
      '*Robe wax*\n${formatCurrency(15000, 'XOF')}\n\nTaille unique, coton.\n\n'
      'Disponible chez Chez Awa — commandez en ligne :\nhttps://www.elm-app.click/boutique/chez-awa',
    );
  });

  test('sans description : pas de ligne vide en trop', () {
    final text = ProductShare.buildText(
      name: 'Savon',
      price: 500,
      currency: 'XOF',
      description: '   ',
      shopName: 'B',
      shopUrl: 'u',
    );
    expect(text.split('\n'), ['*Savon*', formatCurrency(500, 'XOF'), '', 'Disponible chez B — commandez en ligne :', 'u']);
  });

  test('description longue coupée sur un mot (légende de Statut WhatsApp)', () {
    final long = List.filled(200, 'mot').join(' ');
    final text = ProductShare.buildText(
      name: 'P',
      price: 1,
      currency: 'XOF',
      description: long,
      shopName: 'B',
      shopUrl: 'u',
    );
    final details = text.split('\n')[3];
    expect(details.endsWith('mot…'), isTrue);
    expect(details.length, lessThanOrEqualTo(401));
    expect(text.length, lessThan(700));
  });

  test('lien boutique encodé', () {
    expect(ProductShare.boutiqueUrl('chez-awa'), 'https://www.elm-app.click/boutique/chez-awa');
  });
}
