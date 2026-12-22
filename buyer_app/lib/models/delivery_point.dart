/// Point GPS choisi sur la carte : livraison au moment de commander, ou position
/// de la boutique (migration 214).
///
/// Même forme que `orders.delivery_location` lu par le web (migration 003) :
/// `{ latitude, longitude, address? }` — gardé par create_boutique_order
/// (migration 208). Le livreur est guidé jusqu'au point exact.
class DeliveryPoint {
  const DeliveryPoint({required this.latitude, required this.longitude, this.address});

  /// null si le point est absent ou invalide (hors bornes, 0,0 d'un GPS sans signal)
  static DeliveryPoint? fromJson(Object? json) {
    if (json is! Map) return null;
    final lat = _toDouble(json['latitude']);
    final lng = _toDouble(json['longitude']);
    if (lat == null || lng == null || !isValid(lat, lng)) return null;
    final address = '${json['address'] ?? ''}'.trim();
    return DeliveryPoint(latitude: lat, longitude: lng, address: address.isEmpty ? null : address);
  }

  static bool isValid(double lat, double lng) =>
      lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180 && !(lat == 0 && lng == 0);

  final double latitude;
  final double longitude;

  /// Adresse saisie avec le point (repère, quartier)
  final String? address;

  DeliveryPoint withAddress(String? value) {
    final text = (value ?? '').trim();
    return DeliveryPoint(latitude: latitude, longitude: longitude, address: text.isEmpty ? null : text);
  }

  /// Arrondi à 3 décimales (~100 m)
  DeliveryPoint get approximate => DeliveryPoint(
        latitude: double.parse(latitude.toStringAsFixed(3)),
        longitude: double.parse(longitude.toStringAsFixed(3)),
      );

  /// Tel qu'envoyé et enregistré : 6 décimales ≈ 10 cm, bien assez pour une porte
  DeliveryPoint get rounded => DeliveryPoint(
        latitude: double.parse(latitude.toStringAsFixed(6)),
        longitude: double.parse(longitude.toStringAsFixed(6)),
        address: address,
      );

  Map<String, Object?> toJson() => {
        'latitude': rounded.latitude,
        'longitude': rounded.longitude,
        if (address != null) 'address': address,
      };

  String get _coords => '${latitude.toStringAsFixed(6)},${longitude.toStringAsFixed(6)}';

  /// Itinéraire jusqu'au point (ouvre Google Maps / le navigateur)
  Uri get directionsUri => Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$_coords');

  /// Lien court à envoyer (WhatsApp) : ouvre le point sur une carte
  String get mapsLink => 'https://maps.google.com/?q=$_coords';

  @override
  bool operator ==(Object other) =>
      other is DeliveryPoint && other.latitude == latitude && other.longitude == longitude && other.address == address;

  @override
  int get hashCode => Object.hash(latitude, longitude, address);
}

double? _toDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

/// Adresse lisible et courte d'un résultat Nominatim (`address` de /reverse) :
/// « N° Rue, Quartier, Ville » — sans pays ni code postal, inutiles au livreur.
/// null si rien d'exploitable.
String? shortAddressFromNominatim(Object? address) {
  if (address is! Map) return null;
  String? pick(List<String> keys) {
    for (final key in keys) {
      final value = '${address[key] ?? ''}'.trim();
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  final road = pick(['road', 'pedestrian', 'footway', 'path', 'residential']);
  final number = pick(['house_number']);
  final street = road == null ? null : (number == null ? road : '$number $road');
  final area = pick(['neighbourhood', 'quarter', 'suburb', 'city_district', 'hamlet']);
  final city = pick(['city', 'town', 'village', 'municipality', 'county']);
  final parts = <String>[];
  for (final part in [street, area, city]) {
    if (part != null && !parts.contains(part)) parts.add(part);
  }
  return parts.isEmpty ? null : parts.join(', ');
}

/// Même adresse courte (« rue, quartier, ville ») depuis le géocodage inverse MapTiler :
/// une FeatureCollection, du plus précis au plus large, chaque élément typé
/// (`place_type`) et accompagné de ses niveaux englobants (`context`).
String? shortAddressFromMapTiler(Object? json) {
  if (json is! Map) return null;
  final features = json['features'];
  if (features is! List) return null;
  const streetTypes = {'address', 'road', 'street'};
  const areaTypes = {'neighbourhood', 'neighborhood', 'locality', 'suburb', 'municipal_district'};
  const cityTypes = {'place', 'municipality', 'city', 'town', 'village'};
  String? street;
  String? area;
  String? city;

  void consider(Iterable<String> types, String text, String number) {
    if (text.isEmpty) return;
    if (street == null && types.any(streetTypes.contains)) {
      street = number.isEmpty ? text : '$number $text';
    } else if (area == null && types.any(areaTypes.contains)) {
      area = text;
    } else if (city == null && types.any(cityTypes.contains)) {
      city = text;
    }
  }

  for (final feature in features.whereType<Map>()) {
    final types = [for (final t in (feature['place_type'] as List?) ?? const []) '$t'];
    consider(types, '${feature['text'] ?? ''}'.trim(), '${feature['address'] ?? ''}'.trim());
    // Niveaux englobants : id « neighbourhood.123 », « municipality.456 »…
    for (final level in ((feature['context'] as List?) ?? const []).whereType<Map>()) {
      final type = '${level['id'] ?? ''}'.split('.').first;
      consider([type], '${level['text'] ?? ''}'.trim(), '');
    }
  }
  final parts = <String>[];
  for (final part in [street, area, city]) {
    if (part != null && !parts.contains(part)) parts.add(part);
  }
  return parts.isEmpty ? null : parts.join(', ');
}
