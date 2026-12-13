import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/delivery_point.dart';

/// Fond de carte commun (choix du point de livraison, aperçu) : tuiles
/// OpenStreetMap, attribution obligatoire. `--dart-define=MAP_TILE_URL=…`
/// remplace le serveur de tuiles (ex. un fournisseur avec clé, si l'usage
/// dépasse ce que permet la politique d'OpenStreetMap).
class ElmMap {
  ElmMap._();

  static const tileUrl = String.fromEnvironment(
    'MAP_TILE_URL',
    defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  );

  /// Dakar : centre de la carte quand on ne connaît encore aucune position
  static const defaultCenter = LatLng(14.6928, -17.4467);

  static TileLayer tiles() => TileLayer(
        urlTemplate: tileUrl,
        // Exigé par la politique d'usage des tuiles OpenStreetMap
        userAgentPackageName: 'com.elmapp.mobile',
        maxNativeZoom: 19,
      );

  // En bas à gauche : le bas à droite accueille le bouton « Ma position »
  static Widget attribution() => SimpleAttributionWidget(
        alignment: Alignment.bottomLeft,
        source: const Text('OpenStreetMap'),
        onTap: () => launchUrl(
          Uri.parse('https://www.openstreetmap.org/copyright'),
          mode: LaunchMode.externalApplication,
        ),
      );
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
