import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerBusiness biz({Set<String> types = const {}, Set<String> features = const {}}) =>
    PartnerBusiness(id: 'b', name: 'B', role: 'owner', types: types, features: features);

void main() {
  test('boutique : produits seulement', () {
    final b = biz(types: {'retail'}, features: {'retail', 'stock'});
    expect(b.sellsProducts, isTrue);
    expect(b.hasServices, isFalse);
    expect(b.isServiceFirst, isFalse);
  });

  test('atelier seul : prestations, pas de produits', () {
    final b = biz(types: {'service'}, features: {'service'});
    expect(b.sellsProducts, isFalse);
    expect(b.hasServices, isTrue);
    expect(b.isServiceFirst, isTrue);
  });

  test('boutique avec atelier : les deux, boutique d’abord', () {
    final b = biz(types: {'retail'}, features: {'retail', 'service'});
    expect(b.sellsProducts, isTrue);
    expect(b.hasServices, isTrue);
    expect(b.isServiceFirst, isFalse);
  });

  test('service qui vend aussi : les deux, services d’abord', () {
    final b = biz(types: {'service'}, features: {'service', 'retail'});
    expect(b.sellsProducts, isTrue);
    expect(b.isServiceFirst, isTrue);
  });

  test('durée lisible', () {
    expect(formatDuration(45), '45 min');
    expect(formatDuration(60), '1 h');
    expect(formatDuration(90), '1 h 30');
  });
}
