import 'opening_hours.dart';

/// Fiche ouverte : vitrine produits (/boutique) ou catalogue de prestations (/services).
enum VisitKind { boutique, service }

/// Boutique récente ou favorite encore dans l'annuaire ? — RPC directory_visibility
/// (migration 237), mêmes conditions que list_directory_businesses.
class DirectoryVisibility {
  const DirectoryVisibility({required this.listed, required this.hasProducts, required this.hasServices});

  factory DirectoryVisibility.fromJson(Map<String, dynamic> json) => DirectoryVisibility(
        listed: json['listed'] == true,
        hasProducts: json['has_products'] == true,
        hasServices: json['has_services'] == true,
      );

  final bool listed;
  final bool hasProducts;
  final bool hasServices;

  /// Visible pour ce type de visite : la vitrine s'il reste des produits, le
  /// catalogue s'il reste des prestations (comme le filtre de l'annuaire)
  bool shows(VisitKind kind) => listed && (kind == VisitKind.boutique ? hasProducts : hasServices);
}

/// Ligne de l'annuaire — RPC list_directory_businesses (migrations 156, 180).
class DirectoryEntry {
  const DirectoryEntry({
    required this.id,
    required this.name,
    required this.hasProducts,
    required this.hasServices,
    this.logoUrl,
    this.address,
    this.highlights = const [],
    this.coverUrl,
    this.ratingAverage,
    this.ratingCount = 0,
    this.distanceMeters,
    this.isRestaurant = false,
    this.opening,
  });

  factory DirectoryEntry.fromJson(Map<String, dynamic> json) => DirectoryEntry(
        id: json['id'] as String,
        name: json['name'] as String,
        logoUrl: json['logo_url'] as String?,
        address: json['address'] as String?,
        hasProducts: json['has_products'] == true,
        hasServices: json['has_services'] == true,
        highlights: (json['highlights'] as List?)
                ?.map((e) => '$e'.trim())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const [],
        coverUrl: json['cover_url'] as String?,
        ratingAverage: json['rating_avg'] is num
            ? (json['rating_avg'] as num).toDouble()
            : double.tryParse('${json['rating_avg'] ?? ''}'),
        ratingCount: json['rating_count'] is num ? (json['rating_count'] as num).toInt() : 0,
        distanceMeters: (json['distance_m'] as num?)?.toInt(),
        isRestaurant: json['is_restaurant'] == true,
        opening: ShopOpening.fromJson(json),
      );

  final String id;
  final String name;
  final String? logoUrl;
  final String? address;
  final bool hasProducts;
  final bool hasServices;

  /// Ce que vend / propose l'établissement : ses catégories principales, à défaut
  /// quelques produits ou prestations (migration 180 — vide avant)
  final List<String> highlights;

  /// Photo d'un produit en ligne, vignette de la carte
  final String? coverUrl;

  /// Note moyenne des avis vérifiés (migration 192 — null / 0 avant ou sans avis)
  final double? ratingAverage;
  final int ratingCount;

  /// Distance à vol d'oiseau (migration 214) ; null hors « Près de moi », ou si la
  /// boutique n'a pas indiqué sa position
  final int? distanceMeters;

  /// Restaurant, et horaires s'il les a indiqués (migration 264)
  final bool isRestaurant;
  final ShopOpening? opening;
}

/// Filtre de l'annuaire (valeur envoyée en p_kind).
enum DirectoryKind {
  all(null, 'Tout'),
  restaurant('restaurant', 'Restaurants'),
  boutique('boutique', 'Boutiques'),
  service('service', 'Services');

  const DirectoryKind(this.apiValue, this.label);
  final String? apiValue;
  final String label;
}
