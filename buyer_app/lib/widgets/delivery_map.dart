import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/delivery_point.dart';
import 'open_external.dart';

/// Fond de carte commun (choix du point de livraison, aperçu, position de la boutique).
///
/// Production : tuiles MapTiler (`--dart-define=MAPTILER_KEY=…`, variable de CI). Les
/// serveurs publics d'OpenStreetMap interdisent l'usage par une appli à fort trafic :
/// ils ne servent qu'en développement, sans clé. `--dart-define=MAP_TILE_URL=…` remplace
/// le serveur de tuiles dans tous les cas. Attribution obligatoire dans les deux cas.
class ElmMap {
  ElmMap._();

  static const mapTilerKey = AppConfig.mapTilerKey;
  static const _customTileUrl = String.fromEnvironment('MAP_TILE_URL');

  static bool get usesMapTiler => _customTileUrl.isEmpty && mapTilerKey.isNotEmpty;

  /// Tuiles 256 px non « retina » : moins de données mobiles, lisible au zoom de rue
  static String get tileUrl {
    if (_customTileUrl.isNotEmpty) return _customTileUrl;
    if (mapTilerKey.isNotEmpty) {
      return 'https://api.maptiler.com/maps/streets-v2/256/{z}/{x}/{y}.png?key=$mapTilerKey';
    }
    return 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  }

  /// Dakar : centre de la carte quand on ne connaît encore aucune position
  static const defaultCenter = LatLng(14.6928, -17.4467);

  static TileLayer tiles() => TileLayer(
        urlTemplate: tileUrl,
        // Identifie l'appli auprès du serveur de tuiles (exigé par OpenStreetMap)
        userAgentPackageName: 'com.elmapp.mobile',
        maxNativeZoom: 19,
      );

  /// Mention exigée par MapTiler (« © MapTiler © OpenStreetMap contributors ») ou,
  /// sans clé, par OpenStreetMap
  static String get attributionText =>
      usesMapTiler ? '© MapTiler © OpenStreetMap contributors' : '© OpenStreetMap contributors';

  static Uri get attributionUri => Uri.parse(
        usesMapTiler ? 'https://www.maptiler.com/copyright/' : 'https://www.openstreetmap.org/copyright',
      );

  /// Mention en bas à gauche (le bas à droite accueille le bouton « Ma position »).
  /// Pas SimpleAttributionWidget de flutter_map : il préfixe « flutter_map | © », ce
  /// qui doublait le © de la mention, et il est voué à disparaître.
  static Widget attribution() => const _MapAttribution();
}

class _MapAttribution extends StatelessWidget {
  const _MapAttribution();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.bottomLeft,
      child: Material(
        // Sur les tuiles (claires) quel que soit le thème
        color: Colors.white.withValues(alpha: 0.85),
        borderRadius: const BorderRadius.only(topRight: Radius.circular(6)),
        child: InkWell(
          onTap: () => openExternal(context, ElmMap.attributionUri),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Text(
              ElmMap.attributionText,
              style: const TextStyle(fontSize: 11, color: Colors.black87),
            ),
          ),
        ),
      ),
    );
  }
}

/// Repère de livraison : la pointe désigne le point exact
class DeliveryPin extends StatelessWidget {
  const DeliveryPin({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.location_on,
      size: size,
      color: Theme.of(context).colorScheme.error,
      shadows: const [Shadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 2))],
    );
  }
}

/// Aperçu non interactif du point choisi (formulaire de commande). Toucher
/// l'aperçu rouvre le choix du point.
class DeliveryMapPreview extends StatelessWidget {
  const DeliveryMapPreview({super.key, required this.point, this.onTap, this.height = 150});

  final DeliveryPoint point;
  final VoidCallback? onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final position = LatLng(point.latitude, point.longitude);
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            FlutterMap(
              // Nouvel emplacement → nouvelle carte (initialCenter n'est lu qu'une fois)
              key: ValueKey(position),
              options: MapOptions(
                initialCenter: position,
                initialZoom: 16,
                interactionOptions: const InteractionOptions(flags: InteractiveFlag.none),
              ),
              children: [
                ElmMap.tiles(),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: position,
                      width: 40,
                      height: 40,
                      alignment: Alignment.topCenter,
                      child: const DeliveryPin(size: 40),
                    ),
                  ],
                ),
                ElmMap.attribution(),
              ],
            ),
            if (onTap != null)
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onTap),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
