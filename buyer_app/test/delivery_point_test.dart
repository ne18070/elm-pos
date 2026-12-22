import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/delivery_point.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DeliveryPoint', () {
    test('lit la forme de orders.delivery_location (nombres ou textes)', () {
      final point = DeliveryPoint.fromJson({'latitude': 14.6928, 'longitude': '-17.4467', 'address': ' Rue 10 '});
      expect(point, isNotNull);
      expect(point!.latitude, 14.6928);
      expect(point.longitude, -17.4467);
      expect(point.address, 'Rue 10');
    });

    test('point absent ou invalide : null', () {
      expect(DeliveryPoint.fromJson(null), isNull);
      expect(DeliveryPoint.fromJson('14,-17'), isNull);
      expect(DeliveryPoint.fromJson({'latitude': 14.7}), isNull);
      expect(DeliveryPoint.fromJson({'latitude': 91, 'longitude': 0}), isNull);
      expect(DeliveryPoint.fromJson({'latitude': 10, 'longitude': 181}), isNull);
      // 0,0 : GPS sans signal
      expect(DeliveryPoint.fromJson({'latitude': 0, 'longitude': 0}), isNull);
    });

    test('envoyé arrondi à 6 décimales, adresse seulement si saisie', () {
      const point = DeliveryPoint(latitude: 14.69281234567, longitude: -17.44671234567);
      expect(point.toJson(), {'latitude': 14.692812, 'longitude': -17.446712});
      expect(point.withAddress('  Près de la pharmacie ').toJson()['address'], 'Près de la pharmacie');
      expect(point.withAddress('   ').address, isNull);
    });

    test('liens : itinéraire et carte', () {
      const point = DeliveryPoint(latitude: 14.6928, longitude: -17.4467);
      expect(point.directionsUri.toString(), 'https://www.google.com/maps/dir/?api=1&destination=14.692800,-17.446700');
      expect(point.mapsLink, 'https://maps.google.com/?q=14.692800,-17.446700');
    });

    test('gardé avec les coordonnées de la dernière commande', () {
      const details = CustomerDetails(
        name: 'Awa',
        phone: '771234567',
        address: 'Rue 10',
        location: DeliveryPoint(latitude: 14.69, longitude: -17.44),
      );
      final back = CustomerDetails.fromJson(details.toJson());
      expect(back.location, const DeliveryPoint(latitude: 14.69, longitude: -17.44));
      // Coordonnées enregistrées avant la carte : pas de point
      expect(CustomerDetails.fromJson({'name': 'Awa', 'phone': '77'}).location, isNull);
    });
  });

  group('shortAddressFromNominatim', () {
    test('« N° Rue, Quartier, Ville », sans pays ni code postal', () {
      expect(
        shortAddressFromNominatim({
          'house_number': '12',
          'road': 'Rue 10',
          'suburb': 'Médina',
          'city': 'Dakar',
          'postcode': '12500',
          'country': 'Sénégal',
        }),
        '12 Rue 10, Médina, Dakar',
      );
    });

    test('sans rue : quartier et ville ; doublons retirés', () {
      expect(shortAddressFromNominatim({'neighbourhood': 'Ouakam', 'city': 'Dakar'}), 'Ouakam, Dakar');
      expect(shortAddressFromNominatim({'suburb': 'Dakar', 'city': 'Dakar'}), 'Dakar');
    });

    test('rien d’exploitable : null', () {
      expect(shortAddressFromNominatim(null), isNull);
      expect(shortAddressFromNominatim({'country': 'Sénégal'}), isNull);
    });
  });

  group('shortAddressFromMapTiler', () {
    test('rue, quartier et ville lus dans les éléments et leurs niveaux englobants', () {
      expect(
        shortAddressFromMapTiler({
          'type': 'FeatureCollection',
          'features': [
            {
              'place_type': ['address'],
              'text': 'Rue 10',
              'address': '12',
              'context': [
                {'id': 'neighbourhood.1', 'text': 'Médina'},
                {'id': 'municipality.2', 'text': 'Dakar'},
                {'id': 'country.3', 'text': 'Sénégal'},
              ],
            },
            {'place_type': ['neighbourhood'], 'text': 'Médina'},
            {'place_type': ['country'], 'text': 'Sénégal'},
          ],
        }),
        '12 Rue 10, Médina, Dakar',
      );
    });

    test('sans rue : quartier et ville ; doublons retirés', () {
      expect(
        shortAddressFromMapTiler({
          'features': [
            {'place_type': ['neighbourhood'], 'text': 'Ouakam'},
            {'place_type': ['municipality'], 'text': 'Dakar'},
            {'place_type': ['place'], 'text': 'Dakar'},
          ],
        }),
        'Ouakam, Dakar',
      );
    });

    test('réponse vide ou inattendue : null (le client tape son adresse)', () {
      expect(shortAddressFromMapTiler(null), isNull);
      expect(shortAddressFromMapTiler({'features': []}), isNull);
      expect(shortAddressFromMapTiler({'message': 'Invalid key'}), isNull);
      expect(
        shortAddressFromMapTiler({
          'features': [
            {'place_type': ['country'], 'text': 'Sénégal'},
          ],
        }),
        isNull,
      );
    });
  });
}
