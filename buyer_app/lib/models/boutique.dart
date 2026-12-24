// Modèles de la vitrine — miroir de services/supabase/boutique.ts (renderer web).

import '../utils/format.dart';
import 'delivery_point.dart';
import 'delivery_pricing.dart';
import 'opening_hours.dart';

double _toDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

int? _toIntOrNull(Object? value) =>
    value == null ? null : (value is num ? value.toInt() : int.tryParse('$value'));

class BoutiqueInfo {
  const BoutiqueInfo({
    required this.id,
    required this.name,
    required this.currency,
    this.publicSlug,
    this.logoUrl,
    this.phone,
    this.phone2,
    this.deliveryFee,
    this.deliveryFreeFrom,
    this.deliveryZones = const [],
    this.location,
    this.address,
    this.description,
    this.isRestaurant = false,
    this.opening,
  });

  factory BoutiqueInfo.fromJson(Map<String, dynamic> json) => BoutiqueInfo(
        id: json['id'] as String,
        name: json['name'] as String,
        currency: (json['currency'] as String?) ?? 'XOF',
        publicSlug: json['public_slug'] as String?,
        logoUrl: json['logo_url'] as String?,
        phone: phoneOrNull(json['phone'] as String?),
        phone2: phoneOrNull(json['phone2'] as String?),
        deliveryFee: json['delivery_fee'] == null ? null : _toDouble(json['delivery_fee']),
        deliveryFreeFrom: json['delivery_free_from'] == null ? null : _toDouble(json['delivery_free_from']),
        deliveryZones: DeliveryZone.listFromJson(json['delivery_zones']),
        location: DeliveryPoint.fromJson(json),
        address: json['address'] as String?,
        description: (json['description'] as String?)?.trim(),
        isRestaurant: json['type'] == 'restaurant' ||
            (json['types'] is List && (json['types'] as List).contains('restaurant')),
        opening: ShopOpening.fromJson(json),
      );

  final String id;
  final String name;
  final String currency;

  /// Nom lisible du lien public (`/boutique/<slug>`), unique, rempli par le trigger de
  /// la migration 017. null : ligne lue avant ce champ (cache hors ligne)
  final String? publicSlug;

  /// Référence des liens partagés : le slug, sinon l'id (toujours valide). Pas de
  /// slug deviné du nom : deux boutiques du même nom donneraient le même lien.
  String get publicRef {
    final slug = (publicSlug ?? '').trim();
    return slug.isEmpty ? id : slug;
  }

  final String? logoUrl;
  final String? phone;

  /// Second numéro, facultatif (migration 211)
  final String? phone2;

  /// Frais de livraison (migration 212) : null = pas réglé, 0 = gratuit
  final double? deliveryFee;

  /// Livraison gratuite à partir de ce sous-total
  final double? deliveryFreeFrom;

  /// Tarifs par distance (migration 216) ; vide = montant unique
  final List<DeliveryZone> deliveryZones;

  DeliveryPricing get deliveryPricing =>
      DeliveryPricing(fee: deliveryFee, freeFrom: deliveryFreeFrom, zones: deliveryZones, shop: location);
  final String? address;

  /// Position sur la carte (migration 214) ; null = pas indiquée
  final DeliveryPoint? location;

  /// Présentation saisie par le partenaire (migration 181)
  final String? description;

  /// Même règle que `_is_restaurant` (migration 264)
  final bool isRestaurant;

  /// Horaires (migration 264) ; null = non indiqués
  final ShopOpening? opening;

  /// Restaurant hors horaires : le serveur refuse la commande (hint shop_hours).
  /// Une autre boutique la reçoit et la traite à l'ouverture.
  bool get refusesOrdersNow => isRestaurant && opening != null && !opening!.isOpen;
}

class BoutiqueCategory {
  const BoutiqueCategory({required this.id, required this.name, this.sortOrder = 0});

  factory BoutiqueCategory.fromJson(Map<String, dynamic> json) => BoutiqueCategory(
        id: json['id'] as String,
        name: json['name'] as String,
        sortOrder: _toIntOrNull(json['sort_order']) ?? 0,
      );

  final String id;
  final String name;
  final int sortOrder;
}

class BoutiqueVariant {
  const BoutiqueVariant({
    required this.id,
    required this.name,
    this.priceModifier = 0,
    this.stock,
    this.stockConsumption = 1,
  });

  factory BoutiqueVariant.fromJson(Map<String, dynamic> json) {
    final consumption = json['stock_consumption'];
    return BoutiqueVariant(
      id: '${json['id']}',
      name: '${json['name']}',
      priceModifier: _toDouble(json['price_modifier']),
      stock: _toIntOrNull(json['stock']),
      // Même règle que _variant_stock_consumption (migration 157) : 1 sauf nombre > 0
      stockConsumption: consumption is num && consumption > 0 ? consumption.toDouble() : 1,
    );
  }

  final String id;
  final String name;
  final double priceModifier;
  final int? stock;

  /// Unités du stock du PRODUIT consommées par article vendu (ex. pack de 6 → 6)
  final double stockConsumption;
}

class BoutiqueProduct {
  const BoutiqueProduct({
    required this.id,
    required this.name,
    required this.price,
    this.description,
    this.imageUrl,
    this.stock,
    this.trackStock = false,
    this.variants = const [],
    this.categoryId,
    this.category,
  });

  factory BoutiqueProduct.fromJson(Map<String, dynamic> json) {
    final rawVariants = json['variants'];
    // Jointure many-to-one : PostgREST renvoie un objet (parfois une liste selon la relation)
    final rawCategory = json['category'] is List
        ? ((json['category'] as List).isEmpty ? null : (json['category'] as List).first)
        : json['category'];
    return BoutiqueProduct(
      id: json['id'] as String,
      name: json['name'] as String,
      price: _toDouble(json['price']),
      description: json['description'] as String?,
      imageUrl: json['image_url'] as String?,
      stock: _toIntOrNull(json['stock']),
      trackStock: json['track_stock'] == true,
      variants: rawVariants is List
          ? rawVariants
              .whereType<Map>()
              .map((v) => BoutiqueVariant.fromJson(Map<String, dynamic>.from(v)))
              .toList()
          : const [],
      categoryId: json['category_id'] as String?,
      category: rawCategory is Map
          ? BoutiqueCategory.fromJson(Map<String, dynamic>.from(rawCategory))
          : null,
    );
  }

  final String id;
  final String name;
  final double price;
  final String? description;
  final String? imageUrl;
  final int? stock;
  final bool trackStock;
  final List<BoutiqueVariant> variants;
  final String? categoryId;
  final BoutiqueCategory? category;

  bool get hasVariants => variants.isNotEmpty;

  bool get outOfStock => trackStock && (stock ?? 0) <= 0;

  /// Ex. pack de 6 avec 4 unités en stock : épuisé, le serveur refuserait la commande
  bool variantOutOfStock(BoutiqueVariant variant) => trackStock && (maxQuantity(variant) ?? 0) <= 0;

  /// Quantité maximale commandable pour cette seule ligne (null = stock non suivi).
  /// Le stock du produit est partagé par toutes ses variantes : le panier vérifie
  /// aussi le total de toutes ses lignes (Cart.add), comme create_boutique_order.
  int? maxQuantity([BoutiqueVariant? variant]) {
    if (!trackStock) return null;
    final byProduct = ((stock ?? 0) / (variant?.stockConsumption ?? 1)).floor();
    final own = variant?.stock;
    return own != null && own < byProduct ? own : byProduct;
  }

  double priceFor([BoutiqueVariant? variant]) => price + (variant?.priceModifier ?? 0);

  /// Prix affiché d'un produit à options : celui de l'option la moins chère encore
  /// disponible (toutes si aucune ne l'est). Sans option : le prix du produit.
  double get fromPrice {
    if (!hasVariants) return price;
    final inStock = variants.where((v) => !variantOutOfStock(v));
    final choices = inStock.isEmpty ? variants : inStock;
    return choices.map(priceFor).reduce((a, b) => a < b ? a : b);
  }

  /// Les options n'ont pas toutes le même prix : afficher « À partir de »
  bool get priceVaries => hasVariants && variants.map(priceFor).toSet().length > 1;
}

enum DeliveryType {
  pickup('pickup'),
  delivery('delivery');

  const DeliveryType(this.apiValue);
  final String apiValue;
}

enum PaymentMethod {
  cash('cash'),
  mobileMoney('mobile_money'),
  paymentLink('lien_paiement');

  const PaymentMethod(this.apiValue);
  final String apiValue;

  static PaymentMethod? parse(String? value) => values.where((m) => m.apiValue == value).firstOrNull;

  /// Quand régler la boutique, en titre de la consigne [hint] (confirmation)
  String title({required bool isDelivery, bool ownLivreur = false}) {
    if (isDelivery && ownLivreur) return 'À régler avant la livraison';
    if (this == PaymentMethod.paymentLink) return 'À régler avec le lien de paiement';
    return isDelivery ? 'À régler à la livraison' : 'À régler en boutique';
  }

  /// Comment régler, dit au client après la commande (confirmation, puis détail
  /// de la commande). [feePending] : frais de livraison encore à fixer.
  /// [ownLivreur] : livreur choisi par le client (migration 232), la boutique ne lui
  /// confie la commande qu'une fois payée — jamais « à la livraison ».
  String hint({required bool isDelivery, bool feePending = false, bool ownLivreur = false}) {
    if (isDelivery && ownLivreur) {
      return this == PaymentMethod.paymentLink
          ? 'Vous recevrez un lien de paiement sur votre WhatsApp. Réglez-le avant la livraison : '
              'la boutique confie la commande à votre livreur une fois payée.'
          : 'Réglez la boutique par Mobile Money (Wave, Orange Money…) avant la livraison : elle confie '
              'la commande à votre livreur une fois payée. Contactez-la pour savoir où envoyer le paiement.';
    }
    switch (this) {
      case PaymentMethod.paymentLink:
        return 'Vous recevrez un lien de paiement sur votre WhatsApp très prochainement.';
      case PaymentMethod.mobileMoney:
        if (isDelivery && feePending) {
          return 'Vous réglerez par Mobile Money (Wave, Orange Money…) à la livraison. '
              'La boutique vous communiquera le montant exact avec les frais de livraison.';
        }
        return isDelivery
            ? 'Préparez votre Mobile Money (Wave, Orange Money…) pour régler à la livraison.'
            : 'Préparez votre Mobile Money (Wave, Orange Money…) pour régler en boutique.';
      case PaymentMethod.cash:
        if (isDelivery && feePending) {
          return 'Vous réglerez en espèces à la livraison. '
              'La boutique vous communiquera le montant exact avec les frais de livraison.';
        }
        return isDelivery
            ? 'Préparez le montant exact en espèces pour régler à la remise de votre commande.'
            : 'Rendez-vous en boutique et réglez en espèces lors du retrait.';
    }
  }
}

class BoutiqueOrderItem {
  const BoutiqueOrderItem({
    required this.name,
    required this.price,
    required this.quantity,
    required this.total,
  });

  factory BoutiqueOrderItem.fromJson(Map<String, dynamic> json) => BoutiqueOrderItem(
        name: '${json['name']}',
        price: _toDouble(json['price']),
        quantity: _toIntOrNull(json['quantity']) ?? 0,
        total: _toDouble(json['total']),
      );

  final String name;
  final double price;
  final int quantity;
  final double total;
}

class BoutiqueOrderDetail {
  const BoutiqueOrderDetail({
    required this.id,
    required this.status,
    required this.total,
    required this.items,
    this.deliveryFee = 0,
    this.deliveryFeePending = false,
    this.customerName,
    this.customerPhone,
    this.deliveryAddress,
    this.deliveryType,
    this.deliveryStatus,
    this.notes,
    this.reviewRating,
    this.deliveryCode,
    this.deliveryFailedReason,
    this.deliveryArriving = false,
    this.ownLivreur,
    this.paymentMethod,
  });

  factory BoutiqueOrderDetail.fromJson(Map<String, dynamic> json) => BoutiqueOrderDetail(
        id: '${json['id']}',
        status: (json['status'] as String?) ?? 'pending',
        total: _toDouble(json['total']),
        deliveryFee: _toDouble(json['delivery_fee'] ?? 0),
        deliveryFeePending: json['delivery_fee_pending'] == true,
        items: json['items'] is List
            ? (json['items'] as List)
                .whereType<Map>()
                .map((i) => BoutiqueOrderItem.fromJson(Map<String, dynamic>.from(i)))
                .toList()
            : const [],
        customerName: json['customer_name'] as String?,
        customerPhone: phoneOrNull(json['customer_phone'] as String?),
        deliveryAddress: json['delivery_address'] as String?,
        deliveryType: json['delivery_type'] as String?,
        deliveryStatus: json['delivery_status'] as String?,
        notes: json['notes'] as String?,
        reviewRating: _toIntOrNull(json['review_rating']),
        deliveryCode: json['delivery_code'] as String?,
        deliveryFailedReason: json['delivery_failed_reason'] as String?,
        deliveryArriving: json['delivery_arriving'] == true,
        ownLivreur: json['own_livreur'] as bool?,
        paymentMethod: json['payment_method'] as String?,
      );

  final String id;
  final String status;
  final double total;

  /// Frais de livraison, compris dans [total]
  final double deliveryFee;

  /// La boutique doit encore fixer les frais (migration 217) : le total va changer
  final bool deliveryFeePending;
  final List<BoutiqueOrderItem> items;
  final String? customerName;
  final String? customerPhone;
  final String? deliveryAddress;
  final String? deliveryType;
  final String? deliveryStatus;
  final String? notes;

  /// Note déjà donnée sur cette commande (migration 192), sinon null
  final int? reviewRating;

  /// Code à donner au livreur (migration 213) ; null une fois la commande livrée
  final String? deliveryCode;

  /// Dernière livraison non aboutie, tant qu'elle n'est pas repartie (migration 218)
  final String? deliveryFailedReason;

  /// Le livreur a annoncé « J'arrive »
  final bool deliveryArriving;

  /// Livré par le livreur du client (faux dès que la boutique livre avec les siens) ;
  /// null : serveur sans migration 255
  final bool? ownLivreur;

  /// Moyen de paiement choisi (PaymentMethod.apiValue) ; null : inconnu ou migration 255 absente
  final String? paymentMethod;

  /// Mêmes phrases que la notification (/api/client-push/order-notify)
  String? get deliveryFailedText => deliveryFailedReason == null
      ? null
      : switch (deliveryFailedReason) {
          'absent' => 'Le livreur ne vous a pas trouvé à l’adresse indiquée.',
          'unreachable' => 'Le livreur n’a pas réussi à vous joindre.',
          'address' => 'Le livreur n’a pas trouvé votre adresse.',
          'refused' => 'Le livreur indique que la commande a été refusée.',
          'postponed' => 'Votre livraison est reportée à un autre moment.',
          _ => 'Le livreur n’a pas pu vous remettre la commande.',
        };

  bool get isDelivery => deliveryType == DeliveryType.delivery.apiValue;

  /// Payée et remise au client : il peut donner son avis (une seule fois)
  bool get canReview => status == 'paid' && deliveryStatus == 'delivered' && reviewRating == null;
}
