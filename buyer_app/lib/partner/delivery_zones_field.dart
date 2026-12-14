import 'package:flutter/material.dart';

import '../models/delivery_pricing.dart';
import '../utils/format.dart';

/// Saisie des tarifs par distance dans « Ma boutique » (migration 216)
class DeliveryZonesController extends ChangeNotifier {
  DeliveryZonesController(List<DeliveryZone> zones) : _enabled = zones.isNotEmpty {
    for (final zone in zones) {
      rows.add(DeliveryZoneRow(amountInput(zone.km), amountInput(zone.fee)));
    }
  }

  /// Limite de _valid_delivery_zones
  static const maxZones = 6;

  final List<DeliveryZoneRow> rows = [];
  bool _enabled;

  bool get enabled => _enabled;

  set enabled(bool value) {
    _enabled = value;
    if (value && rows.isEmpty) rows.add(DeliveryZoneRow('', ''));
    notifyListeners();
  }

  void add() {
    rows.add(DeliveryZoneRow('', ''));
    notifyListeners();
  }

  /// Plus aucune distance : retour au montant unique
  void removeAt(int index) {
    final row = rows.removeAt(index);
    if (rows.isEmpty) _enabled = false;
    notifyListeners();
    // Les champs le lisent encore pendant cette image
    WidgetsBinding.instance.addPostFrameCallback((_) => row.dispose());
  }

  /// Distances valides, de la plus proche à la plus lointaine ; vide : montant unique
  List<DeliveryZone> get zones {
    if (!_enabled) return const [];
    return [
      for (final row in rows)
        if ((parseAmount(row.km.text), parseAmount(row.fee.text)) case (final km?, final fee?)) DeliveryZone(km, fee),
    ]..sort((a, b) => a.km.compareTo(b.km));
  }

  String? validateKm(String? value, int index) {
    final km = parseAmount(value ?? '');
    if (km == null || km <= 0 || km > 500) return 'Ex : 3';
    final twice = [
      for (var i = 0; i < rows.length; i++)
        if (i != index && parseAmount(rows[i].km.text) == km) i,
    ].isNotEmpty;
    return twice ? 'Déjà saisie' : null;
  }

  static String? validateFee(String? value) {
    final fee = parseAmount(value ?? '');
    return fee == null || fee < 0 ? 'Ex : 1500' : null;
  }

  /// Tarif « plus loin, ou sans position » : moins cher que les distances, il
  /// suffirait au client de ne pas donner sa position
  String? validateFallback(double? fee, String currency) {
    final known = zones;
    if (fee == null || known.isEmpty) return null;
    final highest = known.map((z) => z.fee).reduce((a, b) => a > b ? a : b);
    return fee < highest
        ? 'Au moins ${formatCurrency(highest, currency)}, votre tarif le plus élevé : sinon, un client paierait moins en ne donnant pas sa position.'
        : null;
  }

  @override
  void dispose() {
    for (final row in rows) {
      row.dispose();
    }
    super.dispose();
  }
}

class DeliveryZoneRow {
  DeliveryZoneRow(String km, String fee)
      : km = TextEditingController(text: km),
        fee = TextEditingController(text: fee);

  final TextEditingController km;
  final TextEditingController fee;

  void dispose() {
    km.dispose();
    fee.dispose();
  }
}

class DeliveryZonesField extends StatelessWidget {
  const DeliveryZonesField({super.key, required this.controller, required this.currency, required this.hasLocation});

  final DeliveryZonesController controller;
  final String currency;

  /// La distance se compte depuis la boutique : sa position est nécessaire
  final bool hasLocation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: controller.enabled && hasLocation,
            onChanged: hasLocation ? (v) => controller.enabled = v : null,
            title: const Text('Frais de livraison selon la distance'),
            subtitle: Text(hasLocation
                ? 'Le client voit son tarif en plaçant sa position sur la carte.'
                : 'Placez d’abord votre boutique sur la carte, plus haut.'),
          ),
          if (controller.enabled && hasLocation) ...[
            for (final (index, row) in controller.rows.indexed)
              Padding(
                key: ObjectKey(row),
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: row.km,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(labelText: 'Jusqu’à', suffixText: 'km'),
                        validator: (v) => controller.validateKm(v, index),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: row.fee,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(labelText: 'Frais', suffixText: currencyLabel(currency)),
                        validator: DeliveryZonesController.validateFee,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Retirer cette distance',
                      onPressed: () => controller.removeAt(index),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            if (controller.rows.length < DeliveryZonesController.maxZones)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: controller.add,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Ajouter une distance'),
                ),
              ),
            Text(
              'Distances en ligne droite : la route est souvent plus longue d’un tiers environ.',
              style: hint,
            ),
          ],
        ],
      ),
    );
  }
}
