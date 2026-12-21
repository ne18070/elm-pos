// Commandes du client dans « Mon espace » : celles passées dans l'app (gardées sur
// le téléphone) et celles des boutiques liées avec son numéro (RPC
// client_app_purchases, migration 182), fusionnées en une liste.

import 'boutique.dart';

double _toDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

int _toInt(Object? value) => value is num ? value.toInt() : int.tryParse('$value') ?? 0;

class MyOrderItem {
  const MyOrderItem({
    required this.name,
    required this.quantity,
    required this.total,
    this.productId,
    this.variantId,
  });

  factory MyOrderItem.fromJson(Map<String, dynamic> json) => MyOrderItem(
        name: '${json['name'] ?? ''}',
        quantity: _toInt(json['quantity']),
        total: _toDouble(json['total']),
        productId: json['product_id'] as String?,
        variantId: json['variant_id'] as String?,
      );

  final String name;
  final int quantity;
  final double total;

  /// Pour « Commander à nouveau » (même produit, même variante)
  final String? productId;
  final String? variantId;

  Map<String, Object?> toJson() => {
        'name': name,
        'quantity': quantity,
        'total': total,
        'product_id': productId,
        'variant_id': variantId,
      };
}

/// Où en est la commande, du point de vue du client.
enum MyOrderStage { toPay, toHandOver, done, cancelled, unknown }

class MyOrder {
  const MyOrder({
    required this.businessName,
    required this.createdAt,
    this.id,
    this.token,
    this.businessId,
    this.logoUrl,
    this.currency = 'XOF',
    this.total,
    this.status,
    this.source,
    this.deliveryType,
    this.deliveryStatus,
    this.items = const [],
    this.itemCount = 0,
    this.placedInApp = false,
    this.deliveryCode,
    this.paymentMethod,
    this.ownLivreur,
  });

  /// Ligne de client_app_purchases
  factory MyOrder.fromServer(Map<String, dynamic> json) => MyOrder(
        id: json['id'] as String?,
        token: json['tracking_token'] as String?,
        businessId: json['business_id'] as String?,
        businessName: '${json['business_name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        currency: (json['currency'] as String?) ?? 'XOF',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        total: _toDouble(json['total']),
        status: json['status'] as String?,
        source: json['source'] as String?,
        deliveryType: json['delivery_type'] as String?,
        deliveryStatus: json['delivery_status'] as String?,
        items: ((json['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => MyOrderItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        itemCount: _toInt(json['item_count']),
      );

  /// Entrée gardée sur le téléphone (commande passée dans l'app)
  factory MyOrder.fromJson(Map<String, dynamic> json) => MyOrder(
        id: json['id'] as String?,
        token: json['token'] as String?,
        businessId: json['business_id'] as String?,
        businessName: '${json['business_name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        currency: (json['currency'] as String?) ?? 'XOF',
        createdAt: DateTime.tryParse('${json['created_at']}') ?? DateTime.now(),
        total: json['total'] == null ? null : _toDouble(json['total']),
        status: json['status'] as String?,
        source: (json['source'] as String?) ?? 'boutique',
        deliveryType: json['delivery_type'] as String?,
        deliveryStatus: json['delivery_status'] as String?,
        items: ((json['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => MyOrderItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        itemCount: _toInt(json['item_count']),
        placedInApp: true,
        deliveryCode: json['delivery_code'] as String?,
        paymentMethod: json['payment_method'] as String?,
        ownLivreur: json['own_livreur'] as bool?,
      );

  final String? id;

  /// Jeton public (orders.payment_token) : détail à jour via get_boutique_order.
  /// Commandes en ligne seulement ; null pour un achat en caisse.
  final String? token;
  final String? businessId;
  final String businessName;
  final String? logoUrl;
  final String currency;
  final DateTime createdAt;
  final double? total;
  final String? status;
  final String? source;
  final String? deliveryType;
  final String? deliveryStatus;
  final List<MyOrderItem> items;
  final int itemCount;

  /// Passée depuis ce téléphone (sinon : remontée par une boutique liée)
  final bool placedInApp;

  /// Code à donner au livreur (migration 213), gardé sur le téléphone : il doit
  /// rester lisible sans réseau quand le livreur est à la porte
  final String? deliveryCode;

  /// Moyen de paiement choisi à la commande (PaymentMethod.apiValue), gardé sur le
  /// téléphone : la consigne de paiement reste juste après l'écran de confirmation.
  /// null pour un achat en caisse ou une commande d'une ancienne version.
  final String? paymentMethod;

  /// Livrée par le livreur du client : à payer à la boutique avant la livraison.
  /// null = pas su (achat en caisse, commande d'une ancienne version)
  final bool? ownLivreur;

  /// Code à afficher : une livraison encore attendue
  String? get codeToShow => isDelivery && isOpen && deliveryStatus != 'delivered' ? deliveryCode : null;

  /// Identifiant stable pour fusionner et masquer
  String get key => token ?? id ?? '${businessName}_${createdAt.toIso8601String()}';

  bool get isOnline => source == 'boutique';

  static bool _hasProductIds(List<MyOrderItem> list) => list.any((i) => i.productId != null);

  /// « Commander à nouveau » : commande en ligne d'une boutique connue, articles identifiés
  bool get canReorder => businessId != null && items.any((i) => i.productId != null || i.name.isNotEmpty);
  bool get isDelivery => deliveryType == 'delivery';

  MyOrderStage get stage {
    switch (status) {
      case 'cancelled':
      case 'refunded':
        return MyOrderStage.cancelled;
      case 'pending':
        return MyOrderStage.toPay;
      case 'paid':
        // Achat en caisse : réglé = terminé. En ligne : reste à remettre.
        if (!isOnline || deliveryStatus == 'delivered') return MyOrderStage.done;
        return MyOrderStage.toHandOver;
      default:
        return MyOrderStage.unknown;
    }
  }

  bool get isOpen => stage == MyOrderStage.toPay || stage == MyOrderStage.toHandOver;

  /// Étapes d'une livraison en ligne, pour la frise du détail (null : retrait,
  /// achat en caisse ou commande annulée — une seule étape à montrer)
  static const deliverySteps = ['Reçue', 'En préparation', 'En route', 'Livrée'];
  List<String>? get progressSteps =>
      isOnline && isDelivery && stage != MyOrderStage.cancelled ? deliverySteps : null;

  /// Étape atteinte dans [progressSteps] (le paiement est dit par [stageLabel])
  int get progressIndex {
    if (deliveryStatus == 'delivered' || stage == MyOrderStage.done) return 3;
    if (isOutForDelivery) return 2;
    if (deliveryStatus == 'picking' || deliveryStatus == 'assigned') return 1;
    return 0;
  }

  /// Le livreur est parti avec la commande (delivery_status out_for_delivery, migration 204)
  bool get isOutForDelivery => isDelivery && deliveryStatus == 'out_for_delivery';

  String get stageLabel => switch (stage) {
        // Livraison non payée déjà préparée ou attribuée : paiement à la livraison
        // (la boutique n'avance une commande non payée que dans ce cas)
        MyOrderStage.toPay => isOutForDelivery
            ? 'En route · à régler au livreur'
            : isDelivery && deliveryStatus == 'picking'
                ? 'En préparation · à régler au livreur'
                : isDelivery && deliveryStatus == 'assigned'
                    ? 'À livrer · à régler au livreur'
                    : isOnline
                        ? 'En attente de paiement'
                        : 'À régler',
        // Mêmes étapes que la boutique (Payée · En préparation · À livrer · en route ·
        // Payée & Livrée), dans les mots du client
        MyOrderStage.toHandOver => deliveryStatus == 'picking'
            ? 'Payée · en préparation'
            : !isDelivery
                ? 'Payée · à retirer'
                : isOutForDelivery
                    ? 'Payée · en route'
                    : 'Payée · à livrer',
        MyOrderStage.done => !isOnline
            ? 'Payée'
            : isDelivery
                ? 'Payée & Livrée'
                : 'Payée & Retirée',
        MyOrderStage.cancelled => status == 'refunded' ? 'Remboursée' : 'Annulée',
        MyOrderStage.unknown => 'Envoyée',
      };

  /// « Achat en boutique », « Commande en ligne · livraison »…
  String get kindLabel {
    if (!isOnline) return 'Achat en boutique';
    return isDelivery ? 'Commande en ligne · livraison' : 'Commande en ligne · retrait';
  }

  /// « Thiouraye, Encens ×2 + 3 autres »
  String get itemsSummary {
    if (items.isEmpty) return itemCount > 0 ? '$itemCount article${itemCount > 1 ? 's' : ''}' : '';
    final shown = items.take(2).map((i) => i.quantity > 1 ? '${i.name} ×${i.quantity}' : i.name).join(', ');
    final rest = items.length - 2;
    return rest > 0 ? '$shown + $rest autre${rest > 1 ? 's' : ''}' : shown;
  }

  /// Complète une commande locale avec la version serveur (ou le détail lu par jeton)
  MyOrder mergedWith(MyOrder other) => MyOrder(
        id: other.id ?? id,
        token: token ?? other.token,
        businessId: other.businessId ?? businessId,
        businessName: other.businessName.isNotEmpty ? other.businessName : businessName,
        logoUrl: other.logoUrl ?? logoUrl,
        currency: other.currency,
        createdAt: placedInApp ? createdAt : other.createdAt,
        total: other.total ?? total,
        status: other.status ?? status,
        source: other.source ?? source,
        deliveryType: other.deliveryType ?? deliveryType,
        deliveryStatus: other.deliveryStatus ?? deliveryStatus,
        // Le détail relu par jeton n'a pas les identifiants produit : on garde ceux connus
        items: other.items.isEmpty || (_hasProductIds(items) && !_hasProductIds(other.items)) ? items : other.items,
        itemCount: other.itemCount > 0 ? other.itemCount : itemCount,
        placedInApp: placedInApp || other.placedInApp,
        deliveryCode: other.deliveryCode ?? deliveryCode,
        paymentMethod: other.paymentMethod ?? paymentMethod,
        ownLivreur: other.ownLivreur ?? ownLivreur,
      );

  /// Commande en ligne complétée par son détail relu avec le jeton (get_boutique_order)
  MyOrder withDetail(BoutiqueOrderDetail detail) => mergedWith(
        MyOrder(
          id: detail.id,
          businessName: businessName,
          currency: currency,
          createdAt: createdAt,
          total: detail.total,
          status: detail.status,
          source: 'boutique',
          deliveryType: detail.deliveryType,
          deliveryStatus: detail.deliveryStatus,
          deliveryCode: detail.deliveryCode,
          paymentMethod: detail.paymentMethod,
          ownLivreur: detail.ownLivreur,
          items: [for (final i in detail.items) MyOrderItem(name: i.name, quantity: i.quantity, total: i.total)],
        ),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'token': token,
        'business_id': businessId,
        'business_name': businessName,
        'logo_url': logoUrl,
        'currency': currency,
        'created_at': createdAt.toIso8601String(),
        'total': total,
        'status': status,
        'source': source,
        'delivery_type': deliveryType,
        'delivery_status': deliveryStatus,
        'items': items.map((i) => i.toJson()).toList(),
        'item_count': itemCount,
        'delivery_code': deliveryCode,
        if (paymentMethod != null) 'payment_method': paymentMethod,
        if (ownLivreur != null) 'own_livreur': ownLivreur,
      };
}

/// Une seule liste : commandes du téléphone complétées par le serveur (même jeton
/// ou même id), puis celles des boutiques liées. En cours d'abord, puis récentes.
List<MyOrder> mergeMyOrders(List<MyOrder> local, List<MyOrder> server, {Set<String> hidden = const {}}) {
  final byToken = {for (final o in server) if (o.token != null) o.token!: o};
  final byId = {for (final o in server) if (o.id != null) o.id!: o};
  final used = <MyOrder>{};
  final merged = <MyOrder>[];
  for (final o in local) {
    final match = (o.token != null ? byToken[o.token] : null) ?? (o.id != null ? byId[o.id] : null);
    if (match != null) used.add(match);
    merged.add(match == null ? o : o.mergedWith(match));
  }
  merged.addAll(server.where((o) => !used.contains(o)));
  final visible = merged.where((o) => !hidden.contains(o.key)).toList()
    ..sort((a, b) {
      if (a.isOpen != b.isOpen) return a.isOpen ? -1 : 1;
      return b.createdAt.compareTo(a.createdAt);
    });
  return visible;
}
