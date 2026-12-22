import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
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

/// Position du livreur et sa précision en mètres, selon le téléphone
typedef HandoverPosition = ({DeliveryPoint point, double accuracy});

enum LocationSettingsTarget { none, app, location }

/// Position du téléphone : point sur la carte, boutiques « Près de moi ». La
/// permission est demandée ici, au moment où la personne touche le bouton (jamais
/// au lancement de l'appli).
class LocationService {
  LocationService._();

  /// [otherwise] : que faire sans la position, à la fin des messages
  static Future<void> _ensureAllowed(String otherwise) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw LocationProblem(
        'La localisation est désactivée sur ce téléphone. Activez-la, ou $otherwise.',
        settings: LocationSettingsTarget.location,
      );
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw LocationProblem('Position non autorisée : $otherwise.');
    }
    if (permission == LocationPermission.deniedForever) {
      throw LocationProblem(
        'La position est refusée pour ELM Boutique. Autorisez-la dans les réglages, ou $otherwise.',
        settings: LocationSettingsTarget.app,
      );
    }
  }

  /// Déjà autorisée et activée : la lire n'affichera aucune demande
  static Future<bool> isReady() async {
    final permission = await Geolocator.checkPermission();
    return (permission == LocationPermission.whileInUse || permission == LocationPermission.always) &&
        await Geolocator.isLocationServiceEnabled();
  }

  /// Position approximative pour trier les boutiques par distance : la dernière
  /// connue si elle est récente, sinon une mesure rapide. Arrondie à ~100 m : assez
  /// pour trier, et le point exact du client ne quitte pas le téléphone.
  static Future<DeliveryPoint> nearbyPosition() async {
    const otherwise = 'cherchez votre quartier dans la barre de recherche';
    await _ensureAllowed(otherwise);
    final last = await Geolocator.getLastKnownPosition();
    Position position;
    if (last != null && DateTime.now().difference(last.timestamp).abs() < const Duration(minutes: 10)) {
      position = last;
    } else {
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.medium,
            timeLimit: Duration(seconds: 15),
          ),
        );
      } on TimeoutException {
        if (last == null) {
          throw const LocationProblem('Position introuvable pour le moment. Réessayez, ou $otherwise.');
        }
        position = last;
      }
    }
    return DeliveryPoint(latitude: position.latitude, longitude: position.longitude).approximate;
  }

  /// Livreur : autorise la position pour « Livrée » (migration 215)
  static Future<void> allowHandover() => _ensureAllowed('continuez sans : vous pouvez livrer normalement');

  /// Où est le livreur quand il touche « Livrée ». null si elle manque, sans rien
  /// demander ni lever : la livraison n'attend jamais le GPS.
  static Future<HandoverPosition?> handoverPosition() async {
    try {
      if (!await isReady()) return null;
      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
      } on TimeoutException {
        // Seulement si elle est toute fraîche : plus vieille, c'est le trajet
        final last = await Geolocator.getLastKnownPosition();
        if (last != null && DateTime.now().difference(last.timestamp).abs() < const Duration(minutes: 2)) {
          position = last;
        }
      }
      if (position == null || !DeliveryPoint.isValid(position.latitude, position.longitude)) return null;
      return (
        point: DeliveryPoint(latitude: position.latitude, longitude: position.longitude),
        accuracy: position.accuracy,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<Position> currentPosition() async {
    await _ensureAllowed('déplacez la carte jusqu’à votre adresse');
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

  /// Adresse approximative d'un point pour préremplir le champ « Adresse » quand le
  /// client ne l'a pas encore saisie. Un appel par point confirmé. MapTiler en
  /// production (AppConfig.mapTilerKey) ; sans clé (dev), Nominatim d'OpenStreetMap,
  /// avec l'identifiant de l'appli exigé par sa politique d'usage. null en cas
  /// d'échec : le client tape son adresse.
  static Future<String?> addressOf(double latitude, double longitude) async {
    if (AppConfig.mapTilerKey.isNotEmpty) return _mapTilerAddressOf(latitude, longitude);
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

  /// Géocodage inverse MapTiler (`/geocoding/{lng},{lat}.json`, longitude d'abord)
  static Future<String?> _mapTilerAddressOf(double latitude, double longitude) async {
    try {
      final uri = Uri.https(
        'api.maptiler.com',
        '/geocoding/${longitude.toStringAsFixed(6)},${latitude.toStringAsFixed(6)}.json',
        {'key': AppConfig.mapTilerKey, 'language': 'fr'},
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      return shortAddressFromMapTiler(jsonDecode(utf8.decode(response.bodyBytes)));
    } catch (_) {
      return null;
    }
  }
}
