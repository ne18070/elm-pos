import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/partner/handover_location.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

PartnerOrder _order(Map<String, dynamic> extra) => PartnerOrder.fromJson({'id': 'o', ...extra});

void main() {
  test('texte du lieu de livraison', () {
    const here = {'latitude': 14.7, 'longitude': -17.4, 'accuracy': 12};
    expect(_order({}).handoverPlaceLabel, isNull);
    expect(_order({'handover_location': here}).handoverPlaceLabel, 'Lieu de livraison enregistré');
    expect(_order({'handover_location': here, 'handover_distance_m': 40}).handoverPlaceLabel,
        'Livrée à moins de 100 m du point indiqué par le client');
    expect(
      _order({
        'handover_location': {...here, 'accuracy': 350},
        'handover_distance_m': 2300,
      }).handoverPlaceLabel,
      'Livrée à 2,3 km du point indiqué par le client (GPS peu précis : ± 350 m)',
    );
  });

  test('choix gardé par livreur', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await LocalStore.handoverLocation('a'), isNull);
    await LocalStore.setHandoverLocation('a', true);
    await LocalStore.setHandoverLocation('b', false);
    expect(await LocalStore.handoverLocation('a'), isTrue);
    expect(await LocalStore.handoverLocation('b'), isFalse);
  });

  testWidgets('le livreur choisit, petit écran et grand texte', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final taps = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: Scaffold(
          body: ListView(children: [
            HandoverLocationCard(busy: false, onAccept: () => taps.add('oui'), onDecline: () => taps.add('non')),
          ]),
        ),
      ),
    ));
    await tester.tap(find.text('Activer'));
    await tester.tap(find.text('Non merci'));
    expect(taps, ['oui', 'non']);
    expect(tester.takeException(), isNull);
  });
}
