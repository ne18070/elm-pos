import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/delivery_point.dart';
import 'package:elm_boutique/partner/delivery_zones_field.dart';
import 'package:elm_boutique/screens/checkout_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _two = [
  {'km': 3, 'fee': 1000},
  {'km': 8, 'fee': 2000},
];

BoutiqueInfo _shop({Object? zones = _two, Object? fee, Object? freeFrom, bool located = true}) => BoutiqueInfo.fromJson({
      'id': 'b',
      'name': 'Chez Awa',
      'currency': 'XOF',
      'delivery_fee': fee,
      'delivery_free_from': freeFrom,
      'delivery_zones': zones,
      if (located) ...{'latitude': 14.7, 'longitude': -17.4},
    });

/// À [meters] au nord de la boutique, comme dans le test SQL
DeliveryPoint _at(double meters) => DeliveryPoint(latitude: 14.7 + meters / 111194.92664455874, longitude: -17.4);

String _plain(String s) => s.replaceAll(RegExp(r'[  ]'), ' ');

void main() {
  test('tarif selon la distance : mêmes cas que le serveur', () {
    double? fee(BoutiqueInfo shop, double subtotal, [double? meters]) =>
        shop.deliveryPricing.feeFor(subtotal, meters == null ? null : _at(meters));
    expect(fee(_shop(), 5000, 2000), 1000);
    expect(fee(_shop(), 5000, 5000), 2000);
    expect(fee(_shop(), 5000, 9000), isNull);
    expect(fee(_shop(), 5000), isNull);
    final full = _shop(fee: 3000, freeFrom: 20000);
    expect(fee(full, 5000, 9000), 3000);
    expect(fee(full, 5000), 3000);
    expect(fee(full, 20000, 5000), 0);
    expect(fee(full, 20000, 9000), 3000);
    final exact = _shop(zones: const [{'km': 2.3, 'fee': 700}], fee: 3000);
    expect(fee(exact, 5000, 2300), 700);
    expect(fee(exact, 5000, 2301), 3000);
    expect(fee(_shop(fee: 3000, located: false), 5000, 1000), 3000);
    expect(fee(_shop(zones: null, fee: 1500), 5000, 1000), 1500);
    expect(fee(_shop(zones: 'abc', fee: 1500), 5000, 1000), 1500);
  });

  test('ligne de la vitrine', () {
    // Sans frais indiqués : pas de livraison (migration 244)
    expect(_shop().deliveryPricing.label('XOF'), isNull);
    expect(_plain(_shop(fee: 3000).deliveryPricing.label('XOF')!), 'Livraison : dès 1 000 FCFA selon la distance');
    expect(_plain(_shop(fee: 3000, freeFrom: 20000).deliveryPricing.label('XOF')!),
        'Livraison : dès 1 000 FCFA selon la distance, gratuite dès 20 000 FCFA jusqu’à 8 km');
    expect(_plain(_shop(fee: 1500, located: false).deliveryPricing.label('XOF')!), 'Livraison : 1 500 FCFA');
  });

  testWidgets('annonce au client', (tester) async {
    Future<String> show(BoutiqueInfo info, [DeliveryPoint? point]) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: DeliveryFeeNotice(info: info, subtotal: 5000, point: point))),
      );
      return _plain(tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).join(' | '));
    }

    expect(await show(_shop(freeFrom: 20000)),
        'Frais selon la distance : indiquez votre position sur la carte. | Jusqu’à 3 km : 1 000 FCFA · 8 km : 2 000 FCFA');
    expect(await show(_shop(fee: 3000)), startsWith('Frais de livraison : 3 000 FCFA | Indiquez votre position'));
    expect(await show(_shop(freeFrom: 20000), _at(2000)),
        'Frais de livraison : 1 000 FCFA | Livraison à 2 km de la boutique. | '
        'Plus que 15 000 FCFA d’achats pour la livraison gratuite.');
    expect(await show(_shop(freeFrom: 20000), _at(12000)),
        'Frais de livraison : à voir avec la boutique. | Livraison à 12 km de la boutique, au-delà de 8 km.');
  });

  testWidgets('réglage par la boutique, petit écran', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final zones = DeliveryZonesController(const []);
    addTearDown(zones.dispose);
    final form = GlobalKey<FormState>();
    Future<void> show({required bool located}) => tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Form(
              key: form,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [DeliveryZonesField(controller: zones, currency: 'XOF', hasLocation: located)],
              ),
            ),
          ),
        ));

    await show(located: false);
    await tester.tap(find.byType(Switch));
    expect(zones.enabled, isFalse);

    await show(located: true);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(form.currentState!.validate(), isFalse);
    await tester.tap(find.text('Ajouter une distance'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    for (final (i, text) in ['8', '2 000', '3', '1000'].indexed) {
      await tester.enterText(fields.at(i), text);
    }
    expect(form.currentState!.validate(), isTrue);
    expect([for (final z in zones.zones) (z.km, z.fee)], [(3, 1000), (8, 2000)]);
    expect(zones.validateFallback(1500, 'XOF'), isNotNull);
    expect(zones.validateFallback(2000, 'XOF'), isNull);
    expect(zones.validateFallback(null, 'XOF'), isNull);

    await tester.enterText(fields.at(2), '8');
    expect(form.currentState!.validate(), isFalse);

    // Retirer les deux : retour au montant unique
    await tester.tap(find.byTooltip('Retirer cette distance').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Retirer cette distance'));
    await tester.pumpAndSettle();
    expect(zones.enabled, isFalse);
    expect(zones.zones, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
