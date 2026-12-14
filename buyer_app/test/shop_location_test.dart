import 'dart:convert';

import 'package:elm_boutique/data/boutique_repository.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/delivery_point.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:elm_boutique/widgets/shop_location.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('distance lisible', () {
    expect(distanceLabel(0), 'à moins de 100 m');
    expect(distanceLabel(460), 'à 450 m');
    expect(distanceLabel(990), 'à 1 km');
    expect(distanceLabel(1240), 'à 1,2 km');
    expect(distanceLabel(9970), 'à 10 km');
    expect(distanceLabel(23400), 'à 23 km');
  });

  test('position du client arrondie avant de quitter le téléphone', () {
    final p = const DeliveryPoint(latitude: 14.692837, longitude: -17.446712).approximate;
    expect((p.latitude, p.longitude), (14.693, -17.447));
  });

  test('boutique sans position, ou migration absente', () {
    final base = {'id': '1', 'name': 'Awa', 'currency': 'XOF'};
    expect(BoutiqueInfo.fromJson(base).location, isNull);
    expect(BoutiqueInfo.fromJson({...base, 'latitude': null, 'longitude': null}).location, isNull);
    expect(BoutiqueInfo.fromJson({...base, 'latitude': 14.69, 'longitude': -17.44}).location?.latitude, 14.69);
  });

  group('annuaire', () {
    final bodies = <Map<String, dynamic>>[];
    BoutiqueRepository repo({required bool migrated}) {
      bodies.clear();
      final client = MockClient((request) async {
        final body = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
        bodies.add(body);
        const headers = {'content-type': 'application/json; charset=utf-8'};
        if (!migrated && body.containsKey('p_lat')) {
          return http.Response(jsonEncode({'code': 'PGRST202', 'message': 'not found'}), 404,
              headers: headers, request: request);
        }
        return http.Response(
          jsonEncode([
            {'id': '1', 'name': 'Awa', 'has_products': true, if (body.containsKey('p_lat')) 'distance_m': 1240},
          ]),
          200,
          headers: headers,
          request: request,
        );
      });
      return BoutiqueRepository(SupabaseClient('https://x.test', 'k', httpClient: client));
    }

    const here = DeliveryPoint(latitude: 14.693, longitude: -17.447);

    test('la position n’est envoyée que pour « Près de moi »', () async {
      final r = repo(migrated: true);
      expect((await r.directory()).single.distanceMeters, isNull);
      expect(bodies.single.containsKey('p_lat'), isFalse);
      expect((await r.directory(near: here)).single.distanceMeters, 1240);
      expect(bodies.last['p_lat'], 14.693);
    });

    test('serveur sans la migration 214 : liste habituelle', () async {
      expect((await repo(migrated: false).directory(near: here)).single.name, 'Awa');
      expect(bodies.length, 2);
    });
  });

  testWidgets('« Voir sur la carte » ouvre la fiche avec l’itinéraire', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ShopLocationButton(
          name: 'Awa Mode',
          address: 'Sacré-Cœur 3',
          point: DeliveryPoint(latitude: 14.7, longitude: -17.46),
        ),
      ),
    ));
    await tester.tap(find.text('Voir sur la carte'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('M’y rendre'), findsOneWidget);
    expect(find.text('Sacré-Cœur 3'), findsOneWidget);
  });
}
