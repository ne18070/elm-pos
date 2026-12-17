import 'package:elm_boutique/models/directory.dart';
import 'package:elm_boutique/services/product_share.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';

const _id = '3f2b8c1e-4a5d-4e6f-8a7b-9c0d1e2f3a4b';

ShareItem _product({String name = 'Robe wax', double price = 15000, String? description}) => ShareItem.product(
      ref: 'chez-awa',
      id: _id,
      name: name,
      price: price,
      currency: 'XOF',
      shopName: 'Chez Awa',
      description: description,
    );

void main() {
  test('légende du visuel : seulement « Commandez ici » et le lien direct', () {
    expect(
      ProductShare.buildCaption(_product(description: 'Taille unique, coton.')),
      'Commandez ici 👉 https://www.elm-app.click/boutique/chez-awa?produit=$_id',
    );
  });

  test('sans visuel : nom en gras, prix, description, boutique et lien direct', () {
    final text = ProductShare.buildText(_product(name: ' Robe wax ', description: 'Taille unique, coton.'));
    expect(
      text,
      '*Robe wax*\n${formatCurrency(15000, 'XOF')}\n\nTaille unique, coton.\n\n'
      'Disponible chez Chez Awa\n'
      'Commandez ici 👉 https://www.elm-app.click/boutique/chez-awa?produit=$_id',
    );
  });

  test('sans description : pas de ligne vide en trop', () {
    final lines = ProductShare.buildText(_product(name: 'Savon', price: 500, description: '   ')).split('\n');
    expect(lines.take(4), ['*Savon*', formatCurrency(500, 'XOF'), '', 'Disponible chez Chez Awa']);
  });

  test('description longue coupée sur un mot (légende de Statut WhatsApp)', () {
    final text = ProductShare.buildText(_product(description: List.filled(200, 'mot').join(' ')));
    final details = text.split('\n')[3];
    expect(details.endsWith('mot…'), isTrue);
    expect(details.length, lessThanOrEqualTo(401));
    expect(text.length, lessThan(700));
  });

  test('prestation : durée, « sur devis », lien /services/…?prestation=', () {
    final item = ShareItem.service(
      ref: 'garage-diallo',
      id: _id,
      name: 'Vidange',
      price: 0,
      currency: 'XOF',
      shopName: 'Garage Diallo',
      durationLabel: '1 h 30',
    );
    expect(
      ProductShare.buildText(item),
      '*Vidange*\nPrix sur devis · Durée : 1 h 30\n\n'
      'Proposé par Garage Diallo\n'
      'Faites votre demande ici 👉 https://www.elm-app.click/services/garage-diallo?prestation=$_id',
    );
    expect(
      ProductShare.buildCaption(item),
      'Faites votre demande ici 👉 https://www.elm-app.click/services/garage-diallo?prestation=$_id',
    );
    expect(item.shopUrl, 'https://www.elm-app.click/services/garage-diallo');
  });

  test('lien produit : relu par parseBusinessLink (app) avec le produit', () {
    final target = parseBusinessLink(ProductShare.productUrl('chez-awa', _id))!;
    expect(target.ref, 'chez-awa');
    expect(target.kind, VisitKind.boutique);
    expect(target.productId, _id);
    expect(target.serviceId, isNull);
  });

  test('lien prestation : relu par parseBusinessLink (app) avec la prestation', () {
    final target = parseBusinessLink(ProductShare.serviceUrl('garage-diallo', _id))!;
    expect(target.ref, 'garage-diallo');
    expect(target.kind, VisitKind.service);
    expect(target.serviceId, _id);
    expect(target.productId, isNull);
  });

  test('lien sans élément, élément invalide ou paramètre d\'un autre type : pas de fiche', () {
    expect(parseBusinessLink('https://www.elm-app.click/boutique/chez-awa')!.itemId, isNull);
    expect(parseBusinessLink('https://www.elm-app.click/boutique/chez-awa?produit=abc')!.itemId, isNull);
    expect(parseBusinessLink('https://www.elm-app.click/services/x?produit=$_id')!.itemId, isNull);
    expect(parseBusinessLink('https://www.elm-app.click/boutique/x?prestation=$_id')!.itemId, isNull);
    // Paramètres dans un autre ordre (ex. suivi ajouté par un réseau social)
    expect(
      parseBusinessLink('https://www.elm-app.click/boutique/a?fbclid=x&produit=${_id.toUpperCase()}&utm=1')!.productId,
      _id,
    );
  });

  test('produit à options : « À partir de » dans le texte, montant seul sur la pastille', () {
    final item = ShareItem.product(
      ref: 'chez-awa',
      id: _id,
      name: 'T-shirt',
      price: 6000,
      currency: 'XOF',
      shopName: 'Chez Awa',
      priceFrom: true,
    );
    expect(item.priceText, formatCurrency(6000, 'XOF'));
    expect(item.pricePrefix, 'À partir de');
    expect(ProductShare.buildText(item), startsWith('*T-shirt*\nÀ partir de ${formatCurrency(6000, 'XOF')}\n'));
    expect(_product().pricePrefix, isNull);
  });
}
