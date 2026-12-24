// Modèles de l'espace partenaire — colonnes de public.products / categories.

import '../models/boutique.dart' show BoutiqueProduct;
import '../models/delivery_point.dart';
import '../models/delivery_pricing.dart';
import '../models/opening_hours.dart';
import '../utils/format.dart';

double _toDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

int? _toIntOrNull(Object? value) =>
    value == null ? null : (value is num ? value.toInt() : int.tryParse('$value'));

/// Rôles autorisés à écrire dans products (RLS products_manage, migration 118).
const productManagerRoles = {'owner', 'admin', 'manager'};

class PartnerBusiness {
  const PartnerBusiness({
    required this.id,
    required this.name,
    required this.role,
    this.currency = 'XOF',
    this.logoUrl,
    this.publicSlug,
    this.types = const {},
    this.features = const {},
  });

  factory PartnerBusiness.fromJson(Map<String, dynamic> json) => PartnerBusiness(
        id: json['id'] as String,
        name: (json['name'] as String?) ?? 'Établissement',
        role: (json['member_role'] as String?) ?? '',
        currency: (json['currency'] as String?) ?? 'XOF',
        logoUrl: json['logo_url'] as String?,
        publicSlug: json['public_slug'] as String?,
        types: _stringSet(json['types']),
        features: _stringSet(json['features']),
      );

  final String id;
  final String name;
  final String role;
  final String currency;
  final String? logoUrl;
  final String? publicSlug;
  final Set<String> types;
  final Set<String> features;

  /// Après modification du profil public (onglet Ma boutique)
  PartnerBusiness copyWith({String? name, String? logoUrl, bool clearLogo = false}) => PartnerBusiness(
        id: id,
        name: name ?? this.name,
        role: role,
        currency: currency,
        logoUrl: clearLogo ? null : (logoUrl ?? this.logoUrl),
        publicSlug: publicSlug,
        types: types,
        features: features,
      );

  bool get canManageProducts => productManagerRoles.contains(role);

  /// Catégories produits : RLS categories_manage réservée à admin / owner (migration 002)
  bool get canManageCategories => role == 'owner' || role == 'admin';

  /// Module Prestations / Ateliers (hasFeature(business, 'service') côté web)
  bool get hasServices => features.contains('service') || types.contains('service');

  /// Vend des produits (boutique, restaurant…) : un établissement de services seul
  /// n'a ni onglet Produits ni Commandes en ligne
  bool get sellsProducts =>
      !hasServices || features.contains('retail') || types.any((t) => t != 'service');

  bool get isRestaurant => types.contains('restaurant');

  /// Activité principale « services » : Atelier et Prestations passent en premier
  bool get isServiceFirst => hasServices && (!sellsProducts || types.firstOrNull == 'service');

  /// Référence publique, même règle que buildPublicBusinessRef du web
  String get publicRef {
    final slug = (publicSlug ?? '').trim();
    if (slug.isNotEmpty) return slug;
    final fromName = slugify(name);
    return fromName.isEmpty ? id : fromName;
  }
}

Set<String> _stringSet(Object? value) =>
    value is List ? value.map((e) => '$e').toSet() : const {};

class PartnerCategory {
  const PartnerCategory({required this.id, required this.name});

  factory PartnerCategory.fromJson(Map<String, dynamic> json) =>
      PartnerCategory(id: json['id'] as String, name: json['name'] as String);

  final String id;
  final String name;
}

class PartnerProduct {
  const PartnerProduct({
    required this.id,
    required this.name,
    required this.price,
    required this.isActive,
    this.description,
    this.imageUrl,
    this.categoryId,
    this.categoryName,
    this.trackStock = false,
    this.stock,
    this.variants = const [],
    double? fromPrice,
    this.priceVaries = false,
  }) : fromPrice = fromPrice ?? price;

  factory PartnerProduct.fromJson(Map<String, dynamic> json) {
    final rawCategory = json['category'] is List
        ? ((json['category'] as List).isEmpty ? null : (json['category'] as List).first)
        : json['category'];
    final variants = json['variants'];
    // Prix affiché aux clients : même règle que la vitrine (BoutiqueProduct.fromPrice)
    final asShown = BoutiqueProduct.fromJson({
      'id': json['id'],
      'name': json['name'],
      'price': json['price'],
      'track_stock': json['track_stock'],
      'stock': json['stock'],
      'variants': variants is List ? variants : const [],
    });
    return PartnerProduct(
      id: json['id'] as String,
      name: json['name'] as String,
      price: _toDouble(json['price']),
      isActive: json['is_active'] != false,
      description: json['description'] as String?,
      imageUrl: json['image_url'] as String?,
      categoryId: json['category_id'] as String?,
      categoryName: rawCategory is Map ? rawCategory['name'] as String? : null,
      trackStock: json['track_stock'] == true,
      stock: _toIntOrNull(json['stock']),
      variants: variants is List
          ? [for (final v in variants) if (v is Map) Map<String, dynamic>.from(v)]
          : const [],
      fromPrice: asShown.fromPrice,
      priceVaries: asShown.priceVaries,
    );
  }

  final String id;
  final String name;
  final double price;
  final bool isActive;
  final String? description;
  final String? imageUrl;
  final String? categoryId;
  final String? categoryName;
  final bool trackStock;
  final int? stock;

  /// Options (tailles, couleurs…) telles qu'enregistrées (`products.variants`) : id,
  /// name, price_modifier, plus les champs du web (sku, stock_consumption…) gardés tels quels
  final List<Map<String, dynamic>> variants;

  int get variantCount => variants.length;

  /// Prix vu par les clients : l'option la moins chère encore disponible
  final double fromPrice;

  /// Options à prix différents : « À partir de »
  final bool priceVaries;

  bool get outOfStock => trackStock && (stock ?? 0) <= 0;

  /// Même produit, stock relu sur le serveur (modification refusée : stock changé)
  PartnerProduct withStock(int? value) => PartnerProduct(
        id: id,
        name: name,
        price: price,
        isActive: isActive,
        description: description,
        imageUrl: imageUrl,
        categoryId: categoryId,
        categoryName: categoryName,
        trackStock: trackStock,
        stock: value,
        variants: variants,
        fromPrice: fromPrice,
        priceVaries: priceVaries,
      );
}

/// Champs modifiables depuis l'app (code-barres, prix de gros… restent intacts).
class ProductDraft {
  const ProductDraft({
    required this.name,
    required this.price,
    required this.trackStock,
    this.description,
    this.imageUrl,
    this.categoryId,
    this.stock,
    this.variants,
  });

  final String name;
  final double price;
  final String? description;
  final String? imageUrl;
  final String? categoryId;
  final bool trackStock;

  /// Quantité à écrire, seulement quand la boutique l'a changée : null = stock
  /// laissé tel quel sur le serveur (des ventes ont pu le faire baisser pendant
  /// que le formulaire était ouvert, le renvoyer les annulerait)
  final int? stock;

  /// Options à écrire (`products.variants`), seulement quand la boutique les a
  /// changées : null = laissées telles quelles (modifiées entre-temps sur le web)
  final List<Map<String, dynamic>>? variants;

  Map<String, Object?> toJson() => {
        'name': name,
        'price': price,
        'description': (description ?? '').trim().isEmpty ? null : description!.trim(),
        'image_url': imageUrl,
        'category_id': categoryId,
        'track_stock': trackStock,
        if (stock != null) 'stock': stock,
        if (variants != null) 'variants': variants,
      };
}

// ── Commandes en ligne (orders.source = 'boutique', migration 013/162) ──────

class PartnerOrderItem {
  const PartnerOrderItem({required this.name, required this.quantity, required this.total});

  factory PartnerOrderItem.fromJson(Map<String, dynamic> json) => PartnerOrderItem(
        name: '${json['name'] ?? 'Article'}',
        quantity: _toIntOrNull(json['quantity']) ?? 1,
        total: _toDouble(json['total'] ?? (_toDouble(json['price']) * (_toIntOrNull(json['quantity']) ?? 1))),
      );

  final String name;
  final int quantity;
  final double total;
}

/// Réponse de confirm_order_handover (migration 213)
class HandoverResult {
  const HandoverResult({required this.done, this.wrongCode = false, this.attemptsLeft = 0});

  factory HandoverResult.fromJson(Map<String, dynamic> json) => HandoverResult(
        done: json['ok'] == true,
        wrongCode: json['error'] == 'wrong_code',
        attemptsLeft: (json['attempts_left'] as num?)?.toInt() ?? 0,
      );

  /// Commande livrée ; sinon le code du client est demandé
  final bool done;
  final bool wrongCode;

  /// 0 : plus d'essai, seule la livraison sans code (avec motif) reste possible
  final int attemptsLeft;
}

class PartnerOrder {
  const PartnerOrder({
    required this.id,
    required this.createdAt,
    required this.status,
    required this.total,
    required this.amountPaid,
    required this.deliveryType,
    required this.deliveryStatus,
    required this.items,
    this.customerName,
    this.customerPhone,
    this.customerPhone2,
    this.deliveryFee = 0,
    this.deliveryAddress,
    this.deliveryLocation,
    this.notes,
    this.livreurId,
    this.livreurName,
    this.livreurPhone,
    this.requestedPaymentMethod,
    this.livreurClaimId,
    this.claimName,
    this.handoverCheck,
    this.handoverNote,
    this.handoverLocation,
    this.handoverAccuracy,
    this.handoverDistance,
    this.deliveryFeeOpen = false,
    this.deliveryFeeSetAt,
    this.deliveryFeeEditable = false,
    this.deliveryFailedAt,
    this.deliveryFailedReason,
    this.deliveryFailedNote,
    this.deliveryFailedCount = 0,
    this.deliveryArrivingAt,
    this.canReportDelivery = false,
    this.clientLivreurLabel,
    this.clientLivreurStatus,
    this.source,
  });

  factory PartnerOrder.fromJson(Map<String, dynamic> json) => PartnerOrder(
        id: '${json['id']}',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        status: '${json['status'] ?? 'pending'}',
        total: _toDouble(json['total']),
        amountPaid: _toDouble(json['amount_paid']),
        deliveryType: '${json['delivery_type'] ?? 'pickup'}',
        deliveryStatus: '${json['delivery_status'] ?? 'pending'}',
        items: ((json['items'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => PartnerOrderItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        customerName: json['customer_name'] as String?,
        customerPhone: phoneOrNull(json['customer_phone'] as String?),
        customerPhone2: phoneOrNull(json['customer_phone2'] as String?),
        deliveryFee: _toDouble(json['delivery_fee'] ?? 0),
        deliveryAddress: json['delivery_address'] as String?,
        deliveryLocation: DeliveryPoint.fromJson(json['delivery_location']),
        notes: json['notes'] as String?,
        livreurId: json['livreur_id'] as String?,
        livreurName: (json['livreur'] is Map) ? (json['livreur'] as Map)['name'] as String? : null,
        livreurPhone: (json['livreur'] is Map) ? phoneOrNull((json['livreur'] as Map)['phone'] as String?) : null,
        requestedPaymentMethod: json['requested_payment_method'] as String?,
        livreurClaimId: json['livreur_claim_id'] as String?,
        claimName: (json['claim'] is Map) ? (json['claim'] as Map)['name'] as String? : null,
        handoverCheck: json['handover_check'] as String?,
        handoverNote: json['handover_note'] as String?,
        handoverLocation: DeliveryPoint.fromJson(json['handover_location']),
        handoverAccuracy:
            (json['handover_location'] is Map) ? _toIntOrNull((json['handover_location'] as Map)['accuracy']) : null,
        handoverDistance: _toIntOrNull(json['handover_distance_m']),
        deliveryFeeOpen: json['delivery_fee_open'] == true,
        deliveryFeeSetAt: DateTime.tryParse('${json['delivery_fee_set_at']}')?.toLocal(),
        // Colonne absente : migration 217 pas appliquée, rien n'est proposé
        deliveryFeeEditable: json.containsKey('delivery_fee_open'),
        deliveryFailedAt: DateTime.tryParse('${json['delivery_failed_at']}')?.toLocal(),
        deliveryFailedReason: json['delivery_failed_reason'] as String?,
        deliveryFailedNote: json['delivery_failed_note'] as String?,
        deliveryFailedCount: _toIntOrNull(json['delivery_failed_count']) ?? 0,
        deliveryArrivingAt: DateTime.tryParse('${json['delivery_arriving_at']}')?.toLocal(),
        // Colonne absente : migration 218 pas appliquée, « Non livrée » et « J'arrive » cachés
        canReportDelivery: json.containsKey('delivery_failed_at'),
        clientLivreurLabel: json['client_livreur_label'] as String?,
        clientLivreurStatus: json['client_livreur_status'] as String?,
        source: json['source'] as String?,
      );

  final String id;

  /// null : pas demandé (lectures déjà limitées à la boutique en ligne)
  final String? source;
  bool get isOnline => source == null || source == 'boutique';
  final DateTime createdAt;

  /// Preuve de remise (migration 213) : code · no_code (motif dans [handoverNote]) ·
  /// unchecked (code jamais demandé) ; null : pas livrée, ou commande sans code
  final String? handoverCheck;
  final String? handoverNote;

  /// Où était le livreur à « Livrée » (migration 215), précision en mètres et distance
  /// au point choisi par le client ; null : pas activée, GPS absent, ou pas de point
  final DeliveryPoint? handoverLocation;
  final int? handoverAccuracy;
  final int? handoverDistance;

  /// Même texte que le web (handoverPlaceLabel, renderer/lib/order-delivery.ts)
  String? get handoverPlaceLabel {
    if (handoverLocation == null) return null;
    final distance = handoverDistance;
    final accuracy = handoverAccuracy ?? 0;
    final place = distance == null
        ? 'Lieu de livraison enregistré'
        : 'Livrée ${distanceLabel(distance)} du point indiqué par le client';
    return accuracy > 100 ? '$place (GPS peu précis : ± $accuracy m)' : place;
  }

  String? get handoverLabel => switch (handoverCheck) {
        'code' => 'Livraison confirmée par le code du client',
        'no_code' => 'Livrée sans le code du client'
            '${(handoverNote ?? '').isEmpty ? '' : ' : ${handoverNote!.toLowerCase()}'}',
        'unchecked' => 'Livrée sans que le code du client soit demandé',
        _ => null,
      };

  /// pending (non soldée) · paid · cancelled · refunded
  final String status;
  final double total;
  final double amountPaid;

  /// pickup (retrait) · delivery (livraison)
  final String deliveryType;

  /// pending · picking · assigned (« À livrer ») · out_for_delivery (« En cours de
  /// livraison ») · delivered — migration 204
  final String deliveryStatus;
  final List<PartnerOrderItem> items;
  final String? customerName;
  final String? customerPhone;

  /// Autre numéro à appeler, donné par le client (migration 211)
  final String? customerPhone2;

  /// Frais de livraison, compris dans [total] (migration 212)
  final double deliveryFee;

  /// Frais non annoncés au client en commandant : la boutique les fixe (migration 217).
  /// Sinon, elle peut seulement les baisser.
  final bool deliveryFeeOpen;
  final DateTime? deliveryFeeSetAt;
  final bool deliveryFeeEditable;

  /// Dernière tentative sans succès (migration 218) ; null une fois la livraison
  /// relancée, le motif et le nombre de tentatives restent
  final DateTime? deliveryFailedAt;
  final String? deliveryFailedReason;
  final String? deliveryFailedNote;
  final int deliveryFailedCount;

  /// « J'arrive » envoyé au client pour ce départ
  final DateTime? deliveryArrivingAt;

  /// Livreur choisi par le client à la commande (migration 232) : son nom, et
  /// pending (pas encore répondu), raised (✋ prêt), declined, dismissed (la
  /// boutique livre elle-même), assigned (attribué)
  final String? clientLivreurLabel;
  final String? clientLivreurStatus;

  /// Choix du client encore à traiter par la boutique
  bool get hasClientLivreurChoice =>
      clientLivreurStatus != null &&
      clientLivreurStatus != 'dismissed' &&
      clientLivreurStatus != 'assigned' &&
      livreurId == null &&
      !isCancelled &&
      !isHandedOver;
  final bool canReportDelivery;

  /// Non livrée, et pas encore repartie
  bool get isDeliveryFailed => deliveryFailedAt != null && deliveryStatus == 'assigned' && !isCancelled;

  bool get isDeliveryFeeToSet => deliveryFeeOpen && deliveryFeeSetAt == null && canSetDeliveryFee;

  /// Mêmes conditions que set_order_delivery_fee
  bool get canSetDeliveryFee =>
      deliveryFeeEditable && isDelivery && status == 'pending' && !isHandedOver && (deliveryFeeOpen || deliveryFee > 0);
  final String? deliveryAddress;

  /// Point GPS choisi par le client sur la carte (migration 208)
  final DeliveryPoint? deliveryLocation;
  final String? notes;

  /// Adresse à afficher : celle saisie, sinon celle jointe au point
  String get displayAddress => (deliveryAddress ?? '').trim().isNotEmpty
      ? deliveryAddress!.trim()
      : (deliveryLocation?.address ?? '').trim();

  /// Itinéraire : jusqu'au point exact s'il existe, sinon recherche de l'adresse ;
  /// null sans l'un ni l'autre
  Uri? get directionsUri {
    final point = deliveryLocation;
    if (point != null) return point.directionsUri;
    final address = displayAddress;
    if (address.isEmpty) return null;
    return Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(address)}');
  }

  /// Livreur attribué (livreurs.id), son nom et son téléphone
  final String? livreurId;
  final String? livreurName;
  final String? livreurPhone;

  /// Mode de paiement choisi par le client en commandant : cash · mobile_money · lien_paiement
  final String? requestedPaymentMethod;

  /// ✋ Livreur qui s'est proposé (migration 206) et son nom : proposé à l'attribution
  final String? livreurClaimId;
  final String? claimName;

  /// Un livreur s'est proposé et la commande n'est pas encore attribuée
  bool get hasPendingClaim => livreurClaimId != null && livreurId == null && !isCancelled && !isHandedOver;

  bool get isDelivery => deliveryType == 'delivery';

  /// Paiement à la livraison : la première étape est « Préparer pour livraison »,
  /// le livreur encaisse à la remise (migration 204)
  bool get isCashOnDelivery => isDelivery && status == 'pending' && requestedPaymentMethod == 'cash';

  /// À préparer : première étape en boutique, avant d'attribuer le livreur
  bool get isToPrepare => isDelivery && !isCancelled && deliveryStatus == 'pending';

  /// Encore en boutique (préparation ou attribuée), pas encore partie
  bool get isAwaitingDeparture =>
      isDelivery && !isCancelled && const {'pending', 'picking', 'assigned'}.contains(deliveryStatus);
  bool get isOutForDelivery => deliveryStatus == 'out_for_delivery';

  /// Les étapes livreur sont ouvertes : payée d'avance, ou paiement à la livraison
  bool get deliveryStepsOpen => isPaid || isCashOnDelivery;
  bool get isCancelled => status == 'cancelled' || status == 'refunded';
  bool get isPaid => status == 'paid';
  bool get isHandedOver => deliveryStatus == 'delivered';

  double get balanceDue => (total - amountPaid).clamp(0, double.infinity).toDouble();

  /// Encore une action à faire : encaisser ou remettre au client. Même règle en
  /// SQL : PartnerRepository._openOrderFilter — changer les deux ensemble.
  bool get needsAction => !isCancelled && (!isPaid || !isHandedOver);

  bool get canCollect => status == 'pending' && balanceDue > 0.005;
  /// Une commande à livrer n'est « livrée » qu'encaissée (ENCAISSER_AVANT_LIVRAISON)
  bool get canHandOver =>
      (status == 'pending' || status == 'paid') && !isHandedOver && (!isDelivery || isPaid);
  bool get canCancel => status == 'pending' || status == 'paid';

  String get reference => '#${shortOrderId(id)}';

  int get articleCount => items.fold(0, (sum, i) => sum + i.quantity);
}

/// Fiche livreur (table livreurs) — userId renseigné si elle est reliée à un compte
class PartnerLivreur {
  const PartnerLivreur({required this.id, required this.name, this.phone, this.userId});

  factory PartnerLivreur.fromJson(Map<String, dynamic> json) => PartnerLivreur(
        id: '${json['id']}',
        name: (json['name'] as String?)?.trim().isNotEmpty == true ? (json['name'] as String).trim() : 'Livreur',
        phone: phoneOrNull(json['phone'] as String?),
        userId: json['user_id'] as String?,
      );

  final String id;
  final String name;
  final String? phone;
  final String? userId;
}

/// Livreur sans l'appli : la boutique le prévient par WhatsApp (migration 207)
class LivreurAppStatus {
  const LivreurAppStatus({required this.hasAccount, required this.hasApp});

  /// Compte livreur relié à la fiche (sinon : l'inviter depuis le site, Équipe)
  final bool hasAccount;

  /// Un de ses téléphones reçoit les alertes de la boutique
  final bool hasApp;
}

// ── Ordres de travail (service_orders, migration 024) ───────────────────────

class PartnerServiceOrder {
  const PartnerServiceOrder({
    required this.id,
    required this.orderNumber,
    required this.status,
    required this.total,
    required this.paidAmount,
    required this.createdAt,
    required this.itemNames,
    this.clientName,
    this.clientPhone,
    this.subjectRef,
    this.subjectInfo,
    this.assignedName,
    this.notes,
  });

  factory PartnerServiceOrder.fromJson(Map<String, dynamic> json) => PartnerServiceOrder(
        id: '${json['id']}',
        orderNumber: _toIntOrNull(json['order_number']) ?? 0,
        status: '${json['status'] ?? 'attente'}',
        total: _toDouble(json['total']),
        paidAmount: _toDouble(json['paid_amount']),
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        itemNames: ((json['items'] as List?) ?? [])
            .whereType<Map>()
            .map((e) {
              final qty = _toIntOrNull(e['quantity']) ?? 1;
              return qty > 1 ? '${e['name']} ×$qty' : '${e['name']}';
            })
            .toList(),
        clientName: json['client_name'] as String?,
        clientPhone: phoneOrNull(json['client_phone'] as String?),
        subjectRef: json['subject_ref'] as String?,
        subjectInfo: json['subject_info'] as String?,
        assignedName: json['assigned_name'] as String?,
        notes: json['notes'] as String?,
      );

  final String id;
  final int orderNumber;

  /// attente → en_cours ⇄ pause → termine → paye (annule à tout moment avant paye)
  final String status;
  final double total;
  final double paidAmount;
  final DateTime createdAt;
  final List<String> itemNames;
  final String? clientName;
  final String? clientPhone;
  final String? subjectRef;
  final String? subjectInfo;
  final String? assignedName;
  final String? notes;

  String get reference => 'OT-${orderNumber.toString().padLeft(4, '0')}';

  String get subject => [subjectRef, subjectInfo].whereType<String>().where((s) => s.trim().isNotEmpty).join(' · ');

  bool get isClosed => status == 'paye' || status == 'annule';

  String get statusLabel => serviceStatusLabel(status);

  /// Étapes accessibles depuis le statut actuel (l'encaissement reste à la caisse / sur le web)
  List<String> get nextStatuses => switch (status) {
        'attente' => ['en_cours'],
        'en_cours' => ['termine', 'pause'],
        'pause' => ['en_cours'],
        _ => const [],
      };
}

String serviceStatusLabel(String status) => switch (status) {
      'attente' => 'En attente',
      'en_cours' => 'En cours',
      'pause' => 'En pause',
      'termine' => 'Terminé',
      'paye' => 'Payé',
      'annule' => 'Annulé',
      _ => status,
    };

/// Libellé du bouton qui fait passer l'ordre à [status]
String serviceActionLabel(String status) => switch (status) {
      'en_cours' => 'Démarrer',
      'pause' => 'Mettre en pause',
      'termine' => 'Marquer terminé',
      _ => serviceStatusLabel(status),
    };

/// Statut effectif de l'abonnement — même règle que getEffectiveStatus
/// (services/supabase/subscriptions.ts) : une date dépassée vaut « expiré ».
enum SubscriptionStatus { trial, active, expired, none }

/// Ligne de public.subscriptions renvoyée par le RPC get_my_subscription
/// (abonnement du propriétaire de l'établissement actif).
class PartnerSubscription {
  const PartnerSubscription({required this.status, this.trialEndsAt, this.expiresAt});

  factory PartnerSubscription.fromJson(Map<String, dynamic> json) => PartnerSubscription(
        status: (json['status'] as String?) ?? 'expired',
        trialEndsAt: DateTime.tryParse('${json['trial_ends_at'] ?? ''}'),
        expiresAt: DateTime.tryParse('${json['expires_at'] ?? ''}'),
      );

  final String status;
  final DateTime? trialEndsAt;
  final DateTime? expiresAt;

  static SubscriptionStatus effectiveStatus(PartnerSubscription? sub, [DateTime? now]) {
    if (sub == null) return SubscriptionStatus.none;
    final at = now ?? DateTime.now();
    switch (sub.status) {
      case 'active':
        final end = sub.expiresAt;
        return end != null && end.isBefore(at) ? SubscriptionStatus.expired : SubscriptionStatus.active;
      case 'trial':
        final end = sub.trialEndsAt;
        return end != null && end.isBefore(at) ? SubscriptionStatus.expired : SubscriptionStatus.trial;
      default:
        return SubscriptionStatus.expired;
    }
  }

  /// Date de fin de la période en cours (essai ou abonnement payé)
  DateTime? get endsAt => status == 'trial' ? trialEndsAt : expiresAt;

  /// Jours restants (arrondi au supérieur, comme getTrialDaysRemaining), null sans date de fin
  int? daysRemaining([DateTime? now]) {
    final end = endsAt;
    if (end == null) return null;
    final ms = end.difference(now ?? DateTime.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / Duration.millisecondsPerDay).ceil();
  }
}


/// Prestation du catalogue (public.service_catalog) — vitrine /services et app.
class PartnerServiceItem {
  const PartnerServiceItem({
    required this.id,
    required this.name,
    required this.price,
    required this.isActive,
    this.description,
    this.durationMin,
    this.categoryId,
    this.categoryName,
  });

  factory PartnerServiceItem.fromJson(Map<String, dynamic> json) {
    final rawCategory = json['category'] is List
        ? ((json['category'] as List).isEmpty ? null : (json['category'] as List).first)
        : json['category'];
    return PartnerServiceItem(
      id: json['id'] as String,
      name: json['name'] as String,
      price: _toDouble(json['price']),
      isActive: json['is_active'] != false,
      description: json['description'] as String?,
      durationMin: _toIntOrNull(json['duration_min']),
      categoryId: json['category_id'] as String?,
      categoryName: rawCategory is Map ? rawCategory['name'] as String? : null,
    );
  }

  final String id;
  final String name;
  final double price;
  final bool isActive;
  final String? description;
  final int? durationMin;
  final String? categoryId;
  final String? categoryName;
}

/// Saisie du formulaire de prestation.
class ServiceItemDraft {
  const ServiceItemDraft({
    required this.name,
    required this.price,
    this.description,
    this.durationMin,
    this.categoryId,
  });

  final String name;
  final double price;
  final String? description;
  final int? durationMin;
  final String? categoryId;

  Map<String, Object?> toRow() => {
        'name': name.trim(),
        'price': price,
        'description': (description ?? '').trim().isEmpty ? null : description!.trim(),
        'duration_min': durationMin,
        'category_id': categoryId,
      };
}

/// « 1 h 30 », « 45 min »
String formatDuration(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
}


/// Profil public de l'établissement (vitrine, annuaire) — colonnes de public.businesses.
class ShopProfile {
  const ShopProfile({
    required this.name,
    required this.directoryListed,
    this.phone,
    this.address,
    this.logoUrl,
    this.description,
    this.descriptionSupported = true,
    this.phone2,
    this.phone2Supported = true,
    this.deliveryFee,
    this.deliveryFreeFrom,
    this.deliveryFeeSupported = true,
    this.location,
    this.locationSupported = true,
    this.deliveryZones = const [],
    this.deliveryZonesSupported = true,
    this.openingHours,
    this.openingHoursSupported = true,
  });

  factory ShopProfile.fromJson(
    Map<String, dynamic> json, {
    bool descriptionSupported = true,
    bool phone2Supported = true,
    bool deliveryFeeSupported = true,
    bool locationSupported = true,
    bool deliveryZonesSupported = true,
    bool openingHoursSupported = true,
  }) =>
      ShopProfile(
        name: (json['name'] as String?) ?? '',
        phone: phoneOrNull(json['phone'] as String?),
        phone2: phoneOrNull(json['phone2'] as String?),
        address: json['address'] as String?,
        logoUrl: json['logo_url'] as String?,
        description: json['description'] as String?,
        directoryListed: json['directory_listed'] != false,
        deliveryFee: json['delivery_fee'] == null ? null : _toDouble(json['delivery_fee']),
        deliveryFreeFrom: json['delivery_free_from'] == null ? null : _toDouble(json['delivery_free_from']),
        descriptionSupported: descriptionSupported,
        phone2Supported: phone2Supported,
        deliveryFeeSupported: deliveryFeeSupported,
        location: DeliveryPoint.fromJson(json),
        locationSupported: locationSupported,
        deliveryZones: DeliveryZone.listFromJson(json['delivery_zones']),
        deliveryZonesSupported: deliveryZonesSupported,
        openingHours: OpeningHours.fromJson(json['opening_hours']),
        openingHoursSupported: openingHoursSupported,
      );

  /// Limite de businesses.description (migration 181)
  static const descriptionMaxLength = 500;

  final String name;
  final String? phone;
  final String? address;
  final String? logoUrl;
  final String? description;
  final bool directoryListed;

  /// false tant que la migration 181 n'est pas appliquée : le champ est caché
  final bool descriptionSupported;

  /// Second numéro, facultatif (migration 211)
  final String? phone2;

  /// false tant que la migration 211 n'est pas appliquée : le champ est caché
  final bool phone2Supported;

  /// Frais de livraison (migration 212) : null = pas réglé, 0 = gratuit
  final double? deliveryFee;

  /// Livraison gratuite à partir de ce montant d'articles
  final double? deliveryFreeFrom;

  /// false tant que la migration 212 n'est pas appliquée : les champs sont cachés
  final bool deliveryFeeSupported;

  /// Position sur la carte (migration 214) ; null = pas indiquée
  final DeliveryPoint? location;

  /// false tant que la migration 214 n'est pas appliquée : le champ est caché
  final bool locationSupported;

  /// Frais par distance (migration 216) ; vide = montant unique
  final List<DeliveryZone> deliveryZones;

  /// false tant que la migration 216 n'est pas appliquée : le choix est caché
  final bool deliveryZonesSupported;

  /// Horaires (migration 264) ; null = non indiqués
  final OpeningHours? openingHours;

  /// false tant que la migration 264 n'est pas appliquée : la ligne est cachée
  final bool openingHoursSupported;

  DeliveryPricing get deliveryPricing =>
      DeliveryPricing(fee: deliveryFee, freeFrom: deliveryFreeFrom, zones: deliveryZones, shop: location);

  /// [openingHours] : enveloppé pour distinguer « inchangés » (absent) de « retirés » (null)
  ShopProfile copyWith({
    String? logoUrl,
    bool clearLogo = false,
    bool? directoryListed,
    ({OpeningHours? value})? openingHours,
  }) =>
      ShopProfile(
        name: name,
        phone: phone,
        phone2: phone2,
        deliveryFee: deliveryFee,
        deliveryFreeFrom: deliveryFreeFrom,
        address: address,
        logoUrl: clearLogo ? null : (logoUrl ?? this.logoUrl),
        description: description,
        directoryListed: directoryListed ?? this.directoryListed,
        descriptionSupported: descriptionSupported,
        phone2Supported: phone2Supported,
        deliveryFeeSupported: deliveryFeeSupported,
        location: location,
        locationSupported: locationSupported,
        deliveryZones: deliveryZones,
        deliveryZonesSupported: deliveryZonesSupported,
        openingHours: openingHours == null ? this.openingHours : openingHours.value,
        openingHoursSupported: openingHoursSupported,
      );
}


/// Une boutique demande à rattacher ce livreur par son code ELM (migration 231)
class LivreurLinkRequest {
  const LivreurLinkRequest({
    required this.id,
    required this.businessId,
    required this.businessName,
    this.businessAddress,
  });

  factory LivreurLinkRequest.fromJson(Map<String, dynamic> json) => LivreurLinkRequest(
        id: '${json['id']}',
        businessId: '${json['business_id']}',
        businessName: (json['business_name'] as String?) ?? 'Une boutique',
        businessAddress: json['business_address'] as String?,
      );

  final String id;
  final String businessId;
  final String businessName;
  final String? businessAddress;
}

/// Commande où un client a donné le code de ce livreur (livreur_client_requests,
/// migration 232) : prénom du client et adresse, sans téléphone
class ClientLivreurRequest {
  const ClientLivreurRequest({
    required this.id,
    required this.createdAt,
    required this.businessName,
    this.businessAddress,
    required this.customerName,
    this.deliveryAddress,
    required this.itemCount,
    required this.paid,
    required this.raised,
  });

  factory ClientLivreurRequest.fromJson(Map<String, dynamic> json) => ClientLivreurRequest(
        id: '${json['id']}',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        businessName: (json['business_name'] as String?) ?? 'Une boutique',
        businessAddress: json['business_address'] as String?,
        customerName: ((json['customer_name'] as String?) ?? '').trim(),
        deliveryAddress: json['delivery_address'] as String?,
        itemCount: (json['item_count'] as num?)?.toInt() ?? 0,
        paid: json['paid'] == true,
        raised: json['raised'] == true,
      );

  final String id;
  final DateTime createdAt;
  final String businessName;
  final String? businessAddress;
  final String customerName;
  final String? deliveryAddress;
  final int itemCount;
  final bool paid;

  /// ✋ déjà levée : la boutique peut lui confier la commande une fois payée
  final bool raised;
}

/// Commande à livrer pas encore attribuée, vue par un livreur (livreur_claimable_orders,
/// migration 206) : sans téléphone du client
class ClaimableOrder {
  const ClaimableOrder({
    required this.id,
    required this.createdAt,
    required this.deliveryStatus,
    required this.total,
    required this.itemCount,
    this.status = 'pending',
    required this.cashOnDelivery,
    required this.claimedByMe,
    required this.claimedByOther,
    required this.myOpenCount,
    required this.claimLimit,
    this.customerName,
    this.deliveryAddress,
  });

  factory ClaimableOrder.fromJson(Map<String, dynamic> json) => ClaimableOrder(
        id: '${json['id']}',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        deliveryStatus: '${json['delivery_status'] ?? 'pending'}',
        status: '${json['status'] ?? 'pending'}',
        total: (json['total'] as num?)?.toDouble() ?? 0,
        itemCount: (json['item_count'] as num?)?.toInt() ?? 0,
        cashOnDelivery: json['cash_on_delivery'] == true,
        claimedByMe: json['claimed_by_me'] == true,
        claimedByOther: json['claimed_by_other'] == true,
        myOpenCount: (json['my_open_count'] as num?)?.toInt() ?? 0,
        claimLimit: (json['claim_limit'] as num?)?.toInt() ?? 3,
        customerName: json['customer_name'] as String?,
        deliveryAddress: json['delivery_address'] as String?,
      );

  final String id;
  final DateTime createdAt;
  final String deliveryStatus;

  /// pending (non soldée) · paid
  final String status;
  final double total;
  final int itemCount;
  final bool cashOnDelivery;
  final bool claimedByMe;
  final bool claimedByOther;

  /// Commandes en cours du livreur (mains levées + attribuées, hors « Payée · Livrée »)
  final int myOpenCount;
  final int claimLimit;
  final String? customerName;
  final String? deliveryAddress;

  bool get isPrepared => deliveryStatus == 'picking';

  /// Étape, dans les mots de la boutique (orderStatusOf) : une commande payée pas
  /// encore préparée est « Payée · à préparer », jamais « Nouvelle »
  String get stageLabel => isPrepared
      ? 'En préparation'
      : status == 'paid'
          ? 'Payée · à préparer'
          : 'Nouvelle';
}

// ── « À la une » (migration 260) ───────────────────────────────────────────

/// Ce qui peut être mis à la une : un produit ou une prestation
enum OfferKind {
  product,
  service;

  String get apiValue => name;

  static OfferKind? fromApi(Object? value) => switch (value) {
        'product' => OfferKind.product,
        'service' => OfferKind.service,
        _ => null,
      };
}

typedef OfferRef = ({OfferKind kind, String id});

/// Réponse de `daily_pick` : jour local de la boutique, élément « À la une » déjà
/// partagé aujourd'hui (la carte reste sur lui) et candidats dans l'ordre du serveur.
class DailyPick {
  const DailyPick({required this.day, this.sharedToday, this.candidates = const [], this.reasons = const {}});

  factory DailyPick.fromJson(Map<String, dynamic> json) {
    OfferRef? ref(Object? raw) {
      if (raw is! Map) return null;
      final kind = OfferKind.fromApi(raw['kind']);
      final id = raw['id'];
      return kind == null || id is! String ? null : (kind: kind, id: id);
    }

    final candidates = <OfferRef>[];
    final reasons = <String, String>{};
    for (final raw in (json['candidates'] as List?) ?? const []) {
      final r = ref(raw);
      if (r == null) continue;
      candidates.add(r);
      if ((raw as Map)['reason'] is String) reasons[r.id] = raw['reason'] as String;
    }
    return DailyPick(
      day: (json['day'] as String?) ?? '',
      sharedToday: ref(json['shared_today']),
      candidates: candidates,
      reasons: reasons,
    );
  }

  /// AAAA-MM-JJ
  final String day;
  final OfferRef? sharedToday;
  final List<OfferRef> candidates;

  /// Par id : new · never_shared · rotation
  final Map<String, String> reasons;
}

/// Élément « À la une » retenu : un produit OU une prestation
class PickedOffer {
  const PickedOffer.product(PartnerProduct this.product, {this.sharedToday = false, this.isNew = false})
      : service = null;
  const PickedOffer.service(PartnerServiceItem this.service, {this.sharedToday = false, this.isNew = false})
      : product = null;

  final PartnerProduct? product;
  final PartnerServiceItem? service;

  /// Déjà partagé depuis la carte aujourd'hui
  final bool sharedToday;
  final bool isNew;

  OfferKind get kind => product != null ? OfferKind.product : OfferKind.service;
  String get id => product?.id ?? service!.id;
  String get name => product?.name ?? service!.name;
}

/// Produit partageable en Statut : en ligne, avec photo, pas épuisé
bool dailyPickProductEligible(PartnerProduct p) =>
    p.isActive && (p.imageUrl ?? '').trim().isNotEmpty && !p.outOfStock;

/// Ordre local (sans réponse du serveur : migration 260 absente ou hors ligne) :
/// produits partageables et prestations en ligne, mélangés chaque jour, même ordre
/// toute la journée.
List<OfferRef> localDailyPickOrder(List<PartnerProduct> products, List<PartnerServiceItem> services, String day) {
  int hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h;
  }

  final refs = <OfferRef>[
    for (final p in products)
      if (dailyPickProductEligible(p)) (kind: OfferKind.product, id: p.id),
    for (final s in services)
      if (s.isActive) (kind: OfferKind.service, id: s.id),
  ];
  return refs..sort((a, b) => hash('${a.id}$day').compareTo(hash('${b.id}$day')));
}

/// Élément « À la une » à proposer : celui déjà partagé aujourd'hui, sinon le premier
/// candidat du serveur, puis de l'ordre local, que l'on n'a pas écarté (« Un autre »)
/// sur ce téléphone. null : rien de partageable hors [skipped] (ids).
PickedOffer? dailyPickFrom({
  required List<PartnerProduct> products,
  required List<PartnerServiceItem> services,
  required String day,
  DailyPick? pick,
  Set<String> skipped = const {},
}) {
  final productsById = {for (final p in products) p.id: p};
  final servicesById = {for (final s in services) s.id: s};

  // Candidat du serveur : il a vérifié le stock (options comprises) ; on revérifie
  // seulement ce qui a pu changer depuis sur ce téléphone (masqué, photo retirée)
  PickedOffer? resolve(OfferRef ref, {bool sharedToday = false}) {
    final isNew = pick?.reasons[ref.id] == 'new';
    switch (ref.kind) {
      case OfferKind.product:
        final p = productsById[ref.id];
        if (p == null || !p.isActive || (!sharedToday && (p.imageUrl ?? '').trim().isEmpty)) return null;
        return PickedOffer.product(p, sharedToday: sharedToday, isNew: isNew);
      case OfferKind.service:
        final s = servicesById[ref.id];
        if (s == null || !s.isActive) return null;
        return PickedOffer.service(s, sharedToday: sharedToday, isNew: isNew);
    }
  }

  final shared = pick?.sharedToday;
  if (shared != null) {
    final offer = resolve(shared, sharedToday: true);
    if (offer != null) return offer;
  }
  for (final ref in [...?pick?.candidates, ...localDailyPickOrder(products, services, day)]) {
    if (skipped.contains(ref.id)) continue;
    final offer = resolve(ref);
    if (offer != null) return offer;
  }
  return null;
}
