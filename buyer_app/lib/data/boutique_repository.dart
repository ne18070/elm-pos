import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/appointment.dart';
import '../models/boutique.dart';
import '../models/delivery_point.dart';
import '../models/directory.dart';
import '../models/order_problem.dart';
import '../models/review.dart';
import '../models/service.dart';
import '../models/tracking.dart';
import '../services/analytics.dart';
import '../utils/format.dart';
import 'offline_cache.dart';

/// Accès Supabase de la vitrine — mêmes requêtes et RPC que le renderer web
/// (services/supabase/boutique.ts), avec la clé anon et la RLS publique.
class BoutiqueRepository {
  BoutiqueRepository(this._db, {this.cache});

  final SupabaseClient _db;

  /// Dernières données publiques vues, pour l'affichage immédiat et hors ligne
  /// (null : pas de cache, ex. écran de contact)
  final OfflineCache? cache;

  // ── Cache hors ligne ────────────────────────────────────────────────────
  // Les méthodes réseau enregistrent leur résultat ; les cached*() relisent la
  // dernière version (null si jamais vue ou illisible).

  static String _boutiqueKey(String ref) => 'boutique:${ref.trim().toLowerCase()}';
  static String _productsKey(String businessId) => 'products:$businessId';
  static String _servicesKey(String businessId) => 'services:$businessId';
  static String _directoryKey(DirectoryKind kind) => 'directory:${kind.name}';

  Future<OfflineSnapshot<BoutiqueInfo>?> cachedBoutique(String ref) async {
    final hit = await cache?.read(_boutiqueKey(ref));
    final data = hit?.data;
    if (hit == null || data is! Map) return null;
    return OfflineSnapshot(BoutiqueInfo.fromJson(Map<String, dynamic>.from(data)), hit.savedAt);
  }

  Future<OfflineSnapshot<List<BoutiqueProduct>>?> cachedProducts(String businessId) =>
      _cachedList(_productsKey(businessId), BoutiqueProduct.fromJson);

  Future<OfflineSnapshot<List<ServiceItem>>?> cachedServiceCatalog(String businessId) =>
      _cachedList(_servicesKey(businessId), ServiceItem.fromJson);

  /// 1re page de l'annuaire, sans recherche (celle de l'écran d'accueil)
  Future<OfflineSnapshot<List<DirectoryEntry>>?> cachedDirectory(DirectoryKind kind) =>
      _cachedList(_directoryKey(kind), DirectoryEntry.fromJson);

  Future<OfflineSnapshot<List<T>>?> _cachedList<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    final hit = await cache?.read(key);
    final data = hit?.data;
    if (hit == null || data is! List) return null;
    try {
      final list = data.whereType<Map>().map((r) => fromJson(Map<String, dynamic>.from(r))).toList();
      return OfflineSnapshot(list, hit.savedAt);
    } catch (_) {
      // Format d'une ancienne version de l'app : ignoré, réécrit au prochain chargement
      return null;
    }
  }

  static const _baseInfoColumns = 'id, name, public_slug, logo_url, currency, phone, address, type, types';

  /// Colonnes arrivées avec une migration (181, 211, 212, 214, 216, 264), dans l'ordre : tant
  /// qu'elle n'est pas appliquée, la colonne manque (42703) et on relit sans les
  /// plus récentes plutôt que casser la vitrine.
  static const _recentInfoColumns = [
    'description',
    'phone2',
    'delivery_fee, delivery_free_from',
    'latitude, longitude',
    'delivery_zones',
    'opening_hours, utc_offset_min',
  ];
  static int _recentInfoCount = _recentInfoColumns.length;
  static String get _infoColumns => [_baseInfoColumns, ..._recentInfoColumns.take(_recentInfoCount)].join(', ');

  /// Résout un identifiant, un public_slug ou un slug de nom
  /// (même ordre que findPublicBusinessByRef côté web).
  Future<BoutiqueInfo?> findBoutique(String rawRef) async {
    Map<String, dynamic>? row;
    while (true) {
      try {
        row = await _findBoutique(rawRef);
        break;
      } on PostgrestException catch (e) {
        if (e.code != '42703' || _recentInfoCount == 0) rethrow;
        _recentInfoCount--;
      }
    }
    if (row == null) {
      // Boutique supprimée ou lien changé : plus rien à afficher hors ligne
      await cache?.remove(_boutiqueKey(rawRef));
      return null;
    }
    await cache?.write(_boutiqueKey(rawRef), row);
    final id = '${row['id']}';
    if (_boutiqueKey(id) != _boutiqueKey(rawRef)) await cache?.write(_boutiqueKey(id), row);
    return BoutiqueInfo.fromJson(row);
  }

  /// Frais de livraison à jour : la migration a pu être appliquée depuis le
  /// lancement de l'app, toutes les colonnes sont redemandées
  Future<BoutiqueInfo?> refreshBoutique(String id) {
    _recentInfoCount = _recentInfoColumns.length;
    return findBoutique(id);
  }

  Future<Map<String, dynamic>?> _findBoutique(String rawRef) async {
    final ref = rawRef.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    if (ref.isEmpty) return null;

    if (isUuid(ref)) {
      return _db.from('businesses').select(_infoColumns).eq('id', ref).maybeSingle();
    }

    final bySlug =
        await _db.from('businesses').select(_infoColumns).eq('public_slug', ref).maybeSingle();
    if (bySlug != null) return bySlug;

    final guess = ref.replaceAll('-', ' ');
    final rows = await _db.from('businesses').select(_infoColumns).ilike('name', '%$guess%');
    for (final row in rows) {
      if (slugify('${row['name']}') == ref) return row;
    }
    return null;
  }

  /// Numéro WhatsApp du support ELM, réglé dans le backoffice (Paramètres de paiement) —
  /// le même que la page abonnement du web. null s'il n'est pas renseigné.
  Future<String?> supportWhatsApp() async {
    final row = await _db.from('payment_settings').select('whatsapp_number').eq('id', 1).maybeSingle();
    final digits = digitsOnly('${row?['whatsapp_number'] ?? ''}');
    return digits.length >= 8 ? digits : null;
  }

  static const directoryPageSize = 30;

  /// Annuaire public (RPC list_directory_businesses, migration 156). [near] : les
  /// plus proches de ce point d'abord (migration 214).
  Future<List<DirectoryEntry>> directory({
    String search = '',
    DirectoryKind kind = DirectoryKind.all,
    int offset = 0,
    DeliveryPoint? near,
  }) async {
    final params = {
      'p_search': search.trim().isEmpty ? null : search.trim(),
      'p_kind': kind.apiValue,
      'p_limit': directoryPageSize,
      'p_offset': offset,
    };
    final Object? rows;
    try {
      rows = await _db.rpc(
        'list_directory_businesses',
        params: near == null ? params : {...params, 'p_lat': near.latitude, 'p_lng': near.longitude},
      );
    } on PostgrestException catch (e) {
      // Migration 214 absente : liste habituelle, sans distance
      if (near == null || e.code != 'PGRST202') rethrow;
      return directory(search: search, kind: kind, offset: offset);
    }
    final list = (rows as List).whereType<Map>().map((r) => Map<String, dynamic>.from(r)).toList();
    // Le tri par distance ne vaut que pour l'endroit où il a été fait
    if (offset == 0 && search.trim().isEmpty && near == null) await cache?.write(_directoryKey(kind), list);
    return list.map(DirectoryEntry.fromJson).toList();
  }

  /// État dans l'annuaire des boutiques gardées sur le téléphone (récentes, favorites).
  /// Un id absent de la réponse = établissement supprimé. null : réponse inconnue
  /// (hors ligne, migration 237 absente) — rien ne doit alors être masqué ni oublié.
  Future<Map<String, DirectoryVisibility>?> directoryVisibility(Iterable<String> ids) async {
    final list = ids.where(isUuid).toSet().take(200).toList();
    if (list.isEmpty) return const {};
    try {
      final rows = await _db.rpc('directory_visibility', params: {'p_ids': list});
      return {
        for (final r in (rows as List).whereType<Map>())
          '${r['id']}': DirectoryVisibility.fromJson(Map<String, dynamic>.from(r)),
      };
    } catch (_) {
      return null;
    }
  }

  /// L'établissement prend-il des demandes en ligne (migration 253) ? Réponse inconnue
  /// (hors ligne, migration absente) : true — le serveur tranche à l'envoi.
  Future<bool> takesOrders(String businessId) async {
    try {
      return await _db.rpc('shop_takes_orders', params: {'p_business_id': businessId}) != false;
    } catch (_) {
      return true;
    }
  }

  Future<List<BoutiqueProduct>> products(String businessId) async {
    final rows = await _db
        .from('products')
        .select(
          'id, name, description, price, image_url, stock, track_stock, variants, '
          'category_id, category:categories(id, name, color, sort_order)',
        )
        .eq('business_id', businessId)
        .eq('is_active', true)
        .order('name', ascending: true);
    await cache?.write(_productsKey(businessId), rows);
    return rows.map(BoutiqueProduct.fromJson).toList();
  }

  /// Retourne le payment_token de la commande (sert à afficher la confirmation).
  /// [requestId] : identifiant de cet envoi (LocalStore.orderRequestId). Renvoyé tel quel
  /// après une coupure, il retrouve la commande déjà créée au lieu d'en créer une
  /// seconde (migration 255). `changed` : le contenu renvoyé n'est plus celui de la
  /// commande déjà enregistrée, qui fait foi.
  Future<({String token, bool changed})> createOrder({
    required String requestId,
    required String businessId,
    required String customerName,
    required String customerPhone,
    String? customerPhone2,
    double? deliveryFee,
    double? expectedSubtotal,
    required DeliveryType deliveryType,
    required PaymentMethod paymentMethod,
    required List<Map<String, Object?>> items,
    String? deliveryAddress,
    DeliveryPoint? deliveryLocation,
    String? notes,
    String? livreurCode,
    String? livreurPhone,
    String? livreurName,
  }) async {
    final data = await _db.rpc(
      'create_boutique_order',
      params: {
        'order_data': {
          'request_id': requestId,
          'business_id': businessId,
          'customer_name': customerName,
          'customer_phone': customerPhone,
          // Autre numéro à appeler (migration 211 ; ignoré par un serveur plus ancien)
          if (customerPhone2 != null) 'customer_phone2': customerPhone2,
          'delivery_address': deliveryAddress,
          // Point GPS choisi sur la carte (migration 208 ; ignoré par un serveur plus ancien)
          if (deliveryLocation != null) 'delivery_location': deliveryLocation.toJson(),
          'delivery_type': deliveryType.apiValue,
          // Frais affichés au client (migration 212) : le serveur refuse la commande
          // (FRAIS_LIVRAISON_MODIFIES) si la boutique les a changés entre-temps
          if (deliveryFee != null) ...{
            'delivery_fee': deliveryFee,
            // Cette version connaît les tarifs par distance (migration 216)
            'delivery_fee_by_distance': true,
          },
          'payment_method': paymentMethod.apiValue,
          // Total des articles affiché (migration 241) : le serveur refuse la commande
          // (PRIX_MODIFIES) si des prix ont changé depuis — catalogue hors ligne compris
          if (expectedSubtotal != null) 'expected_subtotal': expectedSubtotal,
          // Livreur choisi par le client, code ELM « LV-… » (migration 232) : pas de
          // frais boutique, jamais en espèces à la livraison
          if (livreurCode != null) 'livreur_code': livreurCode,
          // Son livreur n'a pas encore l'appli (migration 233) : la commande l'attend
          if (livreurPhone != null) ...{'livreur_phone': livreurPhone, 'livreur_name': livreurName},
          'notes': notes,
          'items': items,
        },
      },
    );
    final result = data as Map;
    return (token: '${result['payment_token']}', changed: result['changed'] == true);
  }

  Future<List<ServiceItem>> serviceCatalog(String businessId) async {
    final rows = await _db
        .from('service_catalog')
        .select(
          'id, name, description, price, duration_min, category_id, '
          'category:service_categories(id, name)',
        )
        .eq('business_id', businessId)
        .eq('is_active', true)
        .order('sort_order', ascending: true)
        .order('name', ascending: true);
    await cache?.write(_servicesKey(businessId), rows);
    return rows.map(ServiceItem.fromJson).toList();
  }

  /// Même RPC que la page web /services/[id].
  Future<ServiceRequestResult> createServiceRequest({
    required String businessId,
    required String clientName,
    required String clientPhone,
    required List<Map<String, Object?>> items,
    String? subjectRef,
    String? subjectInfo,
    String? notes,
  }) async {
    final data = await _db.rpc(
      'create_public_service_order',
      params: {
        'p_business_id': businessId,
        'p_client_name': clientName,
        'p_client_phone': clientPhone,
        'p_subject_ref': subjectRef,
        'p_subject_type': 'autre',
        'p_subject_info': subjectInfo,
        'p_notes': notes,
        'p_items': items,
      },
    );
    return ServiceRequestResult.fromJson(Map<String, dynamic>.from(data as Map));
  }

  /// Suivi public (`/track/<jeton>`). Lève [TrackingException] si le lien est invalide.
  Future<TrackingData> tracking(String token) async {
    final data = await _db.rpc('get_public_tracking', params: {'p_token': token});
    if (data is! Map) throw TrackingException(trackingErrorMessage(null));
    final json = Map<String, dynamic>.from(data);
    if (json['error'] != null) throw TrackingException(trackingErrorMessage('${json['error']}'));
    return TrackingData.fromJson(json);
  }

  Future<void> submitFeedback(String token, int rating, String? feedback) async {
    await _db.rpc(
      'submit_service_order_feedback',
      params: {'p_token': token, 'p_rating': rating, 'p_feedback': feedback},
    );
    Analytics.reviewSent(service: true);
  }

  /// Abonne ce téléphone aux notifications du suivi (table client_push_devices).
  Future<void> registerPushDevice(String trackingToken, String fcmToken, String platform) => _db.rpc(
        'register_push_device',
        params: {
          'p_tracking_token': trackingToken,
          'p_fcm_token': fcmToken,
          'p_platform': platform,
        },
      );

  /// Abonne ce téléphone aux étapes d'une commande passée dans l'app (migration 183) :
  /// paiement, préparation, remise / livraison, annulation.
  Future<void> registerOrderPushDevice(String orderToken, String fcmToken, String platform) => _db.rpc(
        'register_order_push_device',
        params: {
          'p_order_token': orderToken,
          'p_fcm_token': fcmToken,
          'p_platform': platform,
        },
      );

  // ── Rendez-vous (migration 185) ──────────────────────────────────────────

  Future<Appointment> requestAppointment({
    required String businessId,
    required String clientName,
    required String clientPhone,
    required DateTime date,
    required AppointmentSlot slot,
    String? time,
    String? serviceItemId,
    String? note,
  }) async {
    final data = await _db.rpc('request_appointment', params: {
      'p_business_id': businessId,
      'p_client_name': clientName.trim(),
      'p_client_phone': clientPhone.trim(),
      'p_requested_date': apiDate(date),
      'p_requested_slot': slot.apiValue,
      'p_requested_time': slot == AppointmentSlot.exact ? time : null,
      'p_service_item_id': serviceItemId,
      'p_client_note': (note ?? '').trim().isEmpty ? null : note!.trim(),
    });
    return Appointment.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<Appointment?> appointment(String token) async {
    final data = await _db.rpc('get_appointment', params: {'p_token': token});
    return data is Map ? Appointment.fromJson(Map<String, dynamic>.from(data)) : null;
  }

  /// [action] : accept (proposition de la boutique) ou cancel. Pour accept,
  /// [expectedScheduledAt] = l'horaire affiché : refusé si la boutique l'a changé.
  Future<Appointment> respondAppointment(String token, String action, {DateTime? expectedScheduledAt}) async {
    final data = await _db.rpc('client_respond_appointment', params: {
      'p_token': token,
      'p_action': action,
      if (expectedScheduledAt != null) 'p_expected_scheduled_at': expectedScheduledAt.toUtc().toIso8601String(),
    });
    return Appointment.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<void> registerAppointmentPushDevice(String token, String fcmToken, String platform) => _db.rpc(
        'register_appointment_push_device',
        params: {'p_token': token, 'p_fcm_token': fcmToken, 'p_platform': platform},
      );

  /// Désabonne ce téléphone d'un suivi (retiré de « Mes suivis »).
  Future<void> unregisterPushDevice(String trackingToken, String fcmToken) => _db.rpc(
        'unregister_push_device',
        params: {'p_tracking_token': trackingToken, 'p_fcm_token': fcmToken},
      );

  /// Remet à zéro la pastille de l'icône de ce téléphone (migration 179) : le
  /// serveur ne compte plus les ordres notifiés avant cette ouverture.
  Future<void> clearPushBadge(String fcmToken) => _db.rpc(
        'app_push_badge_clear',
        params: {'p_fcm_token': fcmToken},
      );

  /// Signalement (et/ou blocage) d'une boutique, d'un produit ou d'une prestation —
  /// RPC report_content (migration 164), traité dans /backoffice/moderation.
  Future<void> reportContent({
    required String businessId,
    required ReportTarget target,
    String? targetId,
    String? reason,
    String? details,
    bool blocked = false,
    required String deviceId,
    required String platform,
  }) =>
      _db.rpc(
        'report_content',
        params: {
          'p_business_id': businessId,
          'p_target_type': target.name,
          'p_target_id': targetId,
          'p_reason': reason,
          'p_details': details,
          'p_blocked': blocked,
          'p_device_id': deviceId,
          'p_platform': platform,
        },
      );

  // ── Avis clients (migration 192) ──────────────────────────────────────────

  static String _reviewSummaryKey(String businessId) => 'reviews:$businessId';

  /// Moyenne et répartition ; le cache sert d'affichage immédiat / hors ligne
  Future<ReviewSummary> reviewSummary(String businessId) async {
    final data = await _db.rpc('business_review_summary', params: {'p_business_id': businessId});
    if (data is! Map) return ReviewSummary.empty;
    final json = Map<String, dynamic>.from(data);
    await cache?.write(_reviewSummaryKey(businessId), json);
    return ReviewSummary.fromJson(json);
  }

  Future<ReviewSummary?> cachedReviewSummary(String businessId) async {
    final data = (await cache?.read(_reviewSummaryKey(businessId)))?.data;
    return data is Map ? ReviewSummary.fromJson(Map<String, dynamic>.from(data)) : null;
  }

  static const reviewsPageSize = 20;

  Future<List<BusinessReview>> reviews(String businessId, {int offset = 0, bool withComment = false}) async {
    final rows = await _db.rpc('list_business_reviews', params: {
      'p_business_id': businessId,
      'p_limit': reviewsPageSize,
      'p_offset': offset,
      'p_with_comment': withComment,
    });
    return (rows as List)
        .whereType<Map>()
        .map((r) => BusinessReview.fromJson(Map<String, dynamic>.from(r)))
        .toList();
  }

  /// Avis sur une commande reçue (jeton de la commande). Refus → [ReviewException].
  Future<void> submitOrderReview(String orderToken, int rating, String? comment) async {
    final data = await _db.rpc('submit_order_review', params: {
      'p_token': orderToken,
      'p_rating': rating,
      'p_comment': (comment ?? '').trim().isEmpty ? null : comment!.trim(),
    });
    if (data is Map && data['error'] != null) {
      throw ReviewException('${data['message'] ?? 'Avis refusé.'}', code: '${data['error']}');
    }
    Analytics.reviewSent(service: false);
  }

  /// Problème signalé sur la commande et motifs possibles (migration 251)
  Future<OrderProblemState> orderProblem(String orderToken) async =>
      _problemState(await _db.rpc('get_order_problem', params: {'p_token': orderToken}));

  /// Refus lisible → [OrderProblemException]
  Future<OrderProblemState> reportOrderProblem(String orderToken, OrderProblemReason reason, String? details) async =>
      _problemState(await _db.rpc('report_order_problem', params: {
        'p_token': orderToken,
        'p_reason': reason.apiValue,
        'p_details': details,
      }));

  /// « C'est réglé » ou « Toujours pas réglé » (ELM prend alors le relais)
  Future<OrderProblemState> confirmOrderProblem(String orderToken, {required bool solved, String? comment}) async =>
      _problemState(await _db.rpc('confirm_order_problem', params: {
        'p_token': orderToken,
        'p_solved': solved,
        'p_comment': comment,
      }));

  static OrderProblemState _problemState(Object? data) {
    if (data is! Map) return const OrderProblemState();
    if (data['error'] != null) throw OrderProblemException('${data['message'] ?? 'Demande refusée.'}');
    return OrderProblemState.fromJson(Map<String, dynamic>.from(data));
  }

  Future<BoutiqueOrderDetail?> order(String token) async {
    final data = await _db.rpc('get_boutique_order', params: {'p_token': token});
    if (data is! Map) return null;
    return BoutiqueOrderDetail.fromJson(Map<String, dynamic>.from(data));
  }
}

/// Contenu signalé (valeur envoyée en p_target_type).
enum ReportTarget { business, product, service }

class TrackingException implements Exception {
  const TrackingException(this.message);

  final String message;

  @override
  String toString() => message;
}
