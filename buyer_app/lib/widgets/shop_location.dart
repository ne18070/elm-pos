import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/delivery_point.dart';
import 'delivery_map.dart';

/// « Voir sur la carte » : la carte n'est chargée qu'au toucher, puis « M'y rendre »
/// ouvre l'itinéraire jusqu'à la boutique (position de la migration 214).
class ShopLocationButton extends StatelessWidget {
  const ShopLocationButton({super.key, required this.name, required this.point, this.address});

  final String name;
  final DeliveryPoint point;
  final String? address;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        onPressed: () => showShopLocation(context, name: name, point: point, address: address),
        icon: const Icon(Icons.place_outlined, size: 18),
        label: const Text('Voir sur la carte'),
      );
}

Future<void> showShopLocation(
  BuildContext context, {
  required String name,
  required DeliveryPoint point,
  String? address,
}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(name, style: theme.textTheme.titleLarge),
                if ((address ?? '').isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    address!,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 12),
                DeliveryMapPreview(point: point, height: 240),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final opened = await launchUrl(point.directionsUri, mode: LaunchMode.externalApplication)
                        .catchError((_) => false);
                    if (!opened) {
                      messenger.showSnackBar(
                        const SnackBar(content: Text('Aucune application disponible pour ouvrir l’itinéraire.')),
                      );
                    }
                  },
                  icon: const Icon(Icons.directions_outlined),
                  label: const Text('M’y rendre'),
                ),
              ],
            ),
          ),
        );
      },
    );
