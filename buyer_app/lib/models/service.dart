// Catalogue de prestations — miroir de services/supabase/services-public.ts (page /services/[id]).

import '../utils/format.dart';

double _toDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

class ServiceCategory {
  const ServiceCategory({required this.id, required this.name});

  final String id;
  final String name;
}

class ServiceItem {
  const ServiceItem({
    required this.id,
    required this.name,
    required this.price,
    this.description,
    this.durationMin,
    this.categoryId,
    this.category,
  });

  factory ServiceItem.fromJson(Map<String, dynamic> json) {
    final rawCategory = json['category'] is List
        ? ((json['category'] as List).isEmpty ? null : (json['category'] as List).first)
        : json['category'];
    return ServiceItem(
      id: json['id'] as String,
      name: json['name'] as String,
      price: _toDouble(json['price']),
      description: json['description'] as String?,
      durationMin: json['duration_min'] is num ? (json['duration_min'] as num).toInt() : null,
      categoryId: json['category_id'] as String?,
      category: rawCategory is Map
          ? ServiceCategory(id: '${rawCategory['id']}', name: '${rawCategory['name']}')
          : null,
    );
  }

  final String id;
  final String name;
  final double price;
  final String? description;
  final int? durationMin;
  final String? categoryId;
  final ServiceCategory? category;

  /// Prix à 0 : l'établissement chiffre la prestation après la demande
  bool get onQuote => price <= 0;

  /// « 15 000 F CFA » ou « Prix sur devis » (même règle que l'espace partenaire)
  String priceLabel(String currency) => onQuote ? 'Prix sur devis' : formatCurrency(price, currency);

  /// « 45 min », « 1 h 30 »
  String? get durationLabel {
    final d = durationMin;
    if (d == null || d <= 0) return null;
    if (d < 60) return '$d min';
    final h = d ~/ 60;
    final m = d % 60;
    return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
  }
}

/// Résultat de la RPC create_public_service_order.
class ServiceRequestResult {
  const ServiceRequestResult({required this.id, this.orderNumber, this.trackingToken});

  factory ServiceRequestResult.fromJson(Map<String, dynamic> json) => ServiceRequestResult(
        id: '${json['id']}',
        orderNumber: json['order_number'] is num ? (json['order_number'] as num).toInt() : null,
        // Renvoyé depuis la migration 159 : suivi immédiat de la demande (/track/<jeton>)
        trackingToken: json['tracking_token'] as String?,
      );

  final String id;
  final int? orderNumber;
  final String? trackingToken;
}

/// Total d'une demande de prestations. Les prestations sur devis n'y sont pas
/// comptées : « Sur devis » si toutes le sont, sinon « 15 000 F CFA + devis ».
String serviceTotalLabel(double total, String currency, {required bool hasQuote}) {
  if (!hasQuote) return formatCurrency(total, currency);
  return total > 0 ? '${formatCurrency(total, currency)} + devis' : 'Sur devis';
}

/// Montant d'une ligne de demande : « Sur devis » pour une prestation à 0
String serviceLineLabel(ServiceItem item, double lineTotal, String currency) =>
    item.onQuote ? 'Sur devis' : formatCurrency(lineTotal, currency);
