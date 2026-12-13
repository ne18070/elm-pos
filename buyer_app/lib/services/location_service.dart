import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../models/delivery_point.dart';

/// Position impossible à obtenir, avec un message pour le client et, le cas
/// échéant, les réglages à ouvrir pour la débloquer.
class LocationProblem implements Exception {
  const LocationProblem(this.message, {this.settings = LocationSettingsTarget.none});

  final String message;
  final LocationSettingsTarget settings;

  @override
  String toString() => message;
}

enum LocationSettingsTarget { none, app, location }

/// Position du téléphone pour choisir le point de livraison. La permission est
/// demandée ici, au moment où le client touche « Ma position » (jamais au
/// lancement de l'appli).
class LocationService {
  LocationService._();

  static Future<Position> currentPosition() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const LocationProblem(
        'La localisation est désactivée sur ce téléphone. Activez-la, ou déplacez la carte jusqu’à votre adresse.',
        settings: LocationSettingsTarget.location,
      );
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw const LocationProblem('Position non autorisée : déplacez la carte jusqu’à votre adresse.');
    }
    if (permission == LocationPermission.deniedForever) {
      throw const LocationProblem(
        'La position est refusée pour ELM Boutique. Autorisez-la dans les réglages, ou déplacez la carte jusqu’à votre adresse.',
        settings: LocationSettingsTarget.app,
      );
    }
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
    } on TimeoutException {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return last;
      throw const LocationProblem(
        'Position introuvable pour le moment (signal GPS faible). Réessayez près d’une fenêtre, '
        'ou déplacez la carte jusqu’à votre adresse.',
      );
    }
  }

  static Future<void> openSettings(LocationSettingsTarget target) async {
    switch (target) {
      case LocationSettingsTarget.app:
        await Geolocator.openAppSettings();
      case LocationSettingsTarget.location:
        await Geolocator.openLocationSettings();
      case LocationSettingsTarget.none:
        break;
    }
  }

  /// Adresse approximative d'un point (Nominatim, OpenStreetMap) pour préremplir
  /// le champ « Adresse » quand le client ne l'a pas encore saisie. Un appel par
  /// point confirmé, avec l'identifiant de l'appli exigé par la politique
  /// d'usage de Nominatim. null en cas d'échec : le client tape son adresse.
  static Future<String?> addressOf(double latitude, double longitude) async {
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': latitude.toStringAsFixed(6),
        'lon': longitude.toStringAsFixed(6),
        'zoom': '18',
        'addressdetails': '1',
        'accept-language': 'fr',
      });
      final response = await http
          .get(uri, headers: const {'User-Agent': 'ELM Boutique (com.elmapp.mobile)'})
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final json = jsonDecode(utf8.decode(response.bodyBytes));
      return json is Map ? shortAddressFromNominatim(json['address']) : null;
    } catch (_) {
      return null;
    }
  }
}
