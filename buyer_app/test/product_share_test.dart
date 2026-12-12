import 'package:elm_boutique/services/product_share.dart';
import 'package:elm_boutique/models/directory.dart';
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
      link: 'https://www.elm-app.click/boutique/chez-awa',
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
      link: 'u',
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
      link: 'u',
    );
    final details = text.split('\n')[3];
    expect(details.endsWith('mot…'), isTrue);
    expect(details.length, lessThanOrEqualTo(401));
    expect(text.length, lessThan(700));
  });

  test('lien boutique encodé', () {
    expect(ProductShare.boutiqueUrl('chez-awa'), 'https://www.elm-app.click/boutique/chez-awa');
  });

  test('lien produit : relu par parseBusinessLink (app) avec le produit', () {
    const id = '3f2b8c1e-4a5d-4e6f-8a7b-9c0d1e2f3a4b';
    final url = ProductShare.productUrl('chez-awa', id);
    expect(url, 'https://www.elm-app.click/boutique/chez-awa?produit=$id');
    final target = parseBusinessLink(url)!;
    expect(target.ref, 'chez-awa');
    expect(target.kind, VisitKind.boutique);
    expect(target.productId, id);
  });

  test('lien boutique seul ou produit invalide : pas de fiche produit', () {
    expect(parseBusinessLink('https://www.elm-app.click/boutique/chez-awa')!.productId, isNull);
    expect(parseBusinessLink('https://www.elm-app.click/boutique/chez-awa?produit=abc')!.productId, isNull);
    expect(parseBusinessLink('https://www.elm-app.click/services/x?produit=3f2b8c1e-4a5d-4e6f-8a7b-9c0d1e2f3a4b')!.productId, isNull);
    // Paramètres dans un autre ordre (ex. suivi ajouté par un réseau social)
    expect(
      parseBusinessLink('https://www.elm-app.click/boutique/a?fbclid=x&produit=3F2B8C1E-4A5D-4E6F-8A7B-9C0D1E2F3A4B&utm=1')!.productId,
      '3f2b8c1e-4a5d-4e6f-8a7b-9c0d1e2f3a4b',
    );
  });
}
