import 'dart:math' as math;

import '../utils/format.dart';
import 'delivery_point.dart';

/// Distance à vol d'oiseau en mètres — même formule et même arrondi que _distance_m
/// (migration 214) : le serveur refuse un montant différent du sien.
int distanceBetween(DeliveryPoint a, DeliveryPoint b) {
  double rad(double degrees) => degrees * math.pi / 180;
  final h = math.pow(math.sin(rad(b.latitude - a.latitude) / 2), 2) +
      math.cos(rad(a.latitude)) * math.cos(rad(b.latitude)) * math.pow(math.sin(rad(b.longitude - a.longitude) / 2), 2);
  return (2 * 6371000 * math.asin(math.min(1, math.sqrt(h)))).round();
}

/// « Jusqu'à [km] : [fee] »
class DeliveryZone {
  const DeliveryZone(this.km, this.fee);

  final double km;
  final double fee;

  int get meters => (km * 1000).round();

  Map<String, Object> toJson() => {'km': km, 'fee': fee};

  /// businesses.delivery_zones ; vide si absent ou illisible (montant unique)
  static List<DeliveryZone> listFromJson(Object? json) {
    if (json is! List) return const [];
    final zones = <DeliveryZone>[];
    for (final zone in json) {
      if (zone is! Map || zone['km'] is! num || zone['fee'] is! num) return const [];
      zones.add(DeliveryZone((zone['km'] as num).toDouble(), (zone['fee'] as num).toDouble()));
    }
    return zones..sort((a, b) => a.km.compareTo(b.km));
  }
}

/// Frais de livraison d'une boutique : montant unique (migration 212) ou selon la
/// distance (migration 216). Même règle que _boutique_delivery_fee (serveur) et
/// boutiqueDeliveryFee (web).
class DeliveryPricing {
  const DeliveryPricing({this.fee, this.freeFrom, this.zones = const [], this.shop});

  /// Montant unique ; avec des distances, tarif « plus loin, ou sans position ».
  /// null = pas de livraison (migration 244), 0 = gratuit
  final double? fee;
  final double? freeFrom;
  final List<DeliveryZone> zones;

  /// Position de la boutique : sans elle, montant unique
  final DeliveryPoint? shop;

  bool get byDistance => zones.isNotEmpty && shop != null;

  int? distanceTo(DeliveryPoint? point) => shop == null || point == null ? null : distanceBetween(shop!, point.rounded);

  /// Tarif de la distance ; null = plus loin, ou position inconnue
  DeliveryZone? zoneFor(DeliveryPoint? point) {
    final distance = byDistance ? distanceTo(point) : null;
    if (distance == null) return null;
    for (final zone in zones) {
      if (distance <= zone.meters) return zone;
    }
    return null;
  }

  double? feeFor(double subtotal, DeliveryPoint? point) {
    final zone = zoneFor(point);
    // Hors des distances réglées, la livraison n'est jamais offerte
    if (byDistance && zone == null) return fee;
    return freeFrom != null && subtotal >= freeFrom! ? 0 : (zone?.fee ?? fee);
  }

  /// La boutique livre : frais indiqués (migration 244), sinon retrait seulement
  bool get offersDelivery => fee != null;

  /// Ligne de la vitrine ; null si la boutique ne livre pas (frais non indiqués)
  String? label(String currency) {
    if (!offersDelivery) return null;
    if (!byDistance) return deliveryFeeLabel(fee, freeFrom, currency);
    final cheapest = zones.map((z) => z.fee).reduce(math.min);
    return [
      cheapest > 0
          ? 'Livraison : dès ${formatCurrency(cheapest, currency)} selon la distance'
          : 'Livraison : tarif selon la distance',
      if (freeFrom != null) 'gratuite dès ${formatCurrency(freeFrom!, currency)} jusqu’à ${kmLabel(zones.last.km)}',
    ].join(', ');
  }

  /// « Jusqu'à 3 km : 1 000 FCFA · 8 km : 2 000 FCFA »
  String zonesLabel(String currency) => 'Jusqu’à ${zones.map((z) => '${kmLabel(z.km)} : '
      '${z.fee > 0 ? formatCurrency(z.fee, currency) : 'gratuit'}').join(' · ')}';
}

String kmLabel(double km) => '${amountInput(km).replaceAll('.', ',')} km';
