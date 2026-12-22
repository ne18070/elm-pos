import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerProduct product(
  String id, {
  bool active = true,
  String? image = 'https://x/p.jpg',
  bool trackStock = false,
  int? stock,
}) =>
    PartnerProduct(
      id: id,
      name: 'Produit $id',
      price: 1000,
      isActive: active,
      imageUrl: image,
      trackStock: trackStock,
      stock: stock,
    );

PartnerServiceItem service(String id, {bool active = true}) =>
    PartnerServiceItem(id: id, name: 'Prestation $id', price: 0, isActive: active);

void main() {
  const day = '2026-12-22';

  test('réponse du serveur lue (produits et prestations)', () {
    final pick = DailyPick.fromJson({
      'day': day,
      'shared_today': {'kind': 'service', 'id': 's1'},
      'candidates': [
        {'kind': 'product', 'id': 'a', 'reason': 'new'},
        {'kind': 'service', 'id': 's1', 'reason': 'rotation'},
        {'kind': 'autre', 'id': 'x'},
      ],
    });
    expect(pick.day, day);
    expect(pick.sharedToday, (kind: OfferKind.service, id: 's1'));
    expect(pick.candidates, [(kind: OfferKind.product, id: 'a'), (kind: OfferKind.service, id: 's1')]);
    expect(pick.reasons['a'], 'new');
  });

  test('premier candidat du serveur, « Nouveauté » transmise', () {
    final pick = DailyPick(
      day: day,
      candidates: const [(kind: OfferKind.product, id: 'b'), (kind: OfferKind.product, id: 'a')],
      reasons: const {'b': 'new'},
    );
    final offer = dailyPickFrom(products: [product('a'), product('b')], services: const [], day: day, pick: pick)!;
    expect(offer.id, 'b');
    expect(offer.kind, OfferKind.product);
    expect(offer.isNew, isTrue);
    expect(offer.sharedToday, isFalse);
  });

  test('atelier sans produits : une prestation à la une', () {
    final pick = DailyPick(day: day, candidates: const [(kind: OfferKind.service, id: 's1')]);
    final offer = dailyPickFrom(products: const [], services: [service('s1')], day: day, pick: pick)!;
    expect(offer.kind, OfferKind.service);
    expect(offer.name, 'Prestation s1');
  });

  test('déjà partagé aujourd’hui : la carte reste dessus', () {
    final pick = DailyPick(
      day: day,
      sharedToday: (kind: OfferKind.product, id: 'a'),
      candidates: const [(kind: OfferKind.product, id: 'b')],
    );
    final offer = dailyPickFrom(products: [product('a'), product('b')], services: const [], day: day, pick: pick)!;
    expect(offer.id, 'a');
    expect(offer.sharedToday, isTrue);
  });

  test('« Un autre » : candidat suivant, puis l’ordre local', () {
    final products = [product('a'), product('b')];
    final services = [service('s1')];
    final pick = DailyPick(
      day: day,
      candidates: const [(kind: OfferKind.product, id: 'a'), (kind: OfferKind.product, id: 'b')],
    );
    PickedOffer? next(Set<String> skipped) =>
        dailyPickFrom(products: products, services: services, day: day, pick: pick, skipped: skipped);
    expect(next({'a'})!.id, 'b');
    expect(next({'a', 'b'})!.id, 's1');
    expect(next({'a', 'b', 's1'}), isNull);
  });

  test('sans serveur : produits en ligne, avec photo, pas épuisés, et prestations en ligne', () {
    final products = [
      product('masqué', active: false),
      product('sans-photo', image: ' '),
      product('épuisé', trackStock: true, stock: 0),
      product('ok1'),
      product('ok2', trackStock: true, stock: 3),
    ];
    final services = [service('s-ok'), service('s-masquée', active: false)];
    final order = localDailyPickOrder(products, services, day).map((r) => r.id).toList();
    expect(order.toSet(), {'ok1', 'ok2', 's-ok'});
    // Même ordre toute la journée
    expect(localDailyPickOrder(products, services, day).map((r) => r.id).toList(), order);
    expect(dailyPickFrom(products: products, services: services, day: day)!.id, order.first);
  });

  test('candidat du serveur masqué depuis ou sans photo : ignoré', () {
    final pick = DailyPick(
      day: day,
      candidates: const [
        (kind: OfferKind.product, id: 'a'),
        (kind: OfferKind.product, id: 'b'),
        (kind: OfferKind.service, id: 's1'),
        (kind: OfferKind.product, id: 'c'),
      ],
    );
    final offer = dailyPickFrom(
      products: [product('a', active: false), product('b', image: null), product('c')],
      services: [service('s1', active: false)],
      day: day,
      pick: pick,
    )!;
    expect(offer.id, 'c');
  });
}
