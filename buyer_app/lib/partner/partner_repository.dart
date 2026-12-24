import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../models/appointment.dart';
import '../models/order_problem.dart';
import 'business_header_client.dart';
import 'dashboard_screen.dart';
import 'expenses_screen.dart';
import 'livreur_cash.dart';
import 'partner_models.dart';
import '../models/review.dart';
import '../services/analytics.dart';
import '../services/crash_reporting.dart';
import '../utils/format.dart';
import '../utils/product_thumbnail.dart';
import '../models/delivery_point.dart';
import '../models/delivery_pricing.dart';
import '../models/opening_hours.dart';

/// Gestion des produits par un partenaire connecté — mêmes tables, RPC et règles
/// que la page Produits du web (services/supabase/products.ts, storage.ts).
///
/// La RLS `products_manage` (migration 118) s'appuie sur l'établissement ACTIF et son
/// rôle (manager, admin, owner) — get_user_business_id / get_user_role, qui suivent
/// l'en-tête x-business-id (migration 189) : [activate] vérifie que la boutique
/// affichée est bien retenue avant toute écriture, sans basculer le profil du compte.
/// Refus renvoyé par une RPC partenaire (`{error, message}`) au lieu d'une
/// exception SQL — code client inconnu/expiré, trop d'essais, numéro à vérifier.
class PartnerActionError implements Exception {
  const PartnerActionError(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

class PartnerRepository {
  PartnerRepository(this._db);

  final SupabaseClient _db;

  static const _productColumns =
      'id, name, description, price, image_url, category_id, track_stock, stock, '
      'is_active, variants, category:categories(id, name)';

  /// Établissements où l'utilisateur peut gérer les produits.
  Future<List<PartnerBusiness>> myBusinesses() async {
    final rows = await _db.rpc('get_my_businesses');
    final list = (rows as List)
        .whereType<Map>()
        .map((r) => PartnerBusiness.fromJson(Map<String, dynamic>.from(r)))
        .toList();
    _businessCount = list.length;
    return list;
  }

  /// Nombre d'établissements du compte (tous rôles), connu après [myBusinesses]
  int? _businessCount;

  /// Le compte n'appartient qu'à un établissement : une commande ou un rendez-vous
  /// que la RLS ne renvoie pas n'est alors pas celui d'une autre boutique du compte.
  bool get hasSingleBusiness => _businessCount == 1;

  /// Crée l'établissement du compte inscrit depuis l'app — mêmes RPC que l'onboarding web
  /// (secteur « boutique » ou « services », migration 187), sans données de démonstration :
  /// l'établissement part vide, rien de fictif n'apparaît dans l'annuaire public.
  ///
  /// Création, essai gratuit et fin d'onboarding (email de bienvenue) en UNE transaction
  /// (create_business_with_trial, migration 256) : une coupure ne laisse jamais un
  /// établissement sans essai. [requestId], gardé jusqu'au succès, renvoie l'établissement
  /// déjà créé quand la réponse s'est perdue, au lieu d'en créer un second.
  Future<void> createBusiness(String name, {required String sector, required String requestId}) async {
    try {
      await _db.rpc('create_business_with_trial', params: {
        'p_name': name.trim(),
        'p_sector': sector,
        'p_request_id': requestId,
      });
      Analytics.businessCreated(services: sector == 'services');
    } on PostgrestException catch (e) {
      // Migration 256 pas encore appliquée (fonction inconnue) : l'ancien enchaînement
      if (e.code != 'PGRST202') rethrow;
      final businessId = await _db.rpc('create_business_v2', params: {'p_name': name.trim(), 'p_sector': sector});
      await _db.rpc('activate_trial_v2', params: {'p_biz_id': businessId});
      await _db.from('businesses').update({'onboarding_done': true}).eq('id', '$businessId');
      Analytics.businessCreated(services: sector == 'services');
    }
    // L'établissement EXISTE : un rafraîchissement raté du jeton (réseau) ne doit pas
    // être présenté comme un échec de création. La session se rafraîchit d'elle-même.
    try {
      await _db.auth.refreshSession();
    } catch (_) {}
  }

  /// Demande de suppression du compte (migration 176), traitée par l'équipe ELM.
  Future<void> requestAccountDeletion(String? reason) async {
    await _db.rpc('request_account_deletion', params: {'p_reason': reason});
  }

  /// Rend [businessId] actif pour la RLS de CE téléphone : l'en-tête x-business-id
  /// (migration 189), retenu par le serveur seulement si le compte en est membre.
  ///
  /// Plus de switch_business ici : il réécrit users.business_id / users.role pour tout
  /// le compte, et ouvrir une boutique sur le téléphone faisait perdre au web et à la
  /// caisse restés sur une autre leur Realtime et leurs contrôles de rôle. La bascule
  /// ne reste qu'en secours, quand le serveur ignore l'en-tête (migration 189 absente)
  /// ou ne retient pas cette boutique (membership manquante) : comme avant, elle refuse
  /// un non-membre.
  Future<void> activate(String businessId) async {
    // Requêtes de l'app sur CETTE boutique, quoi que basculent le web ou la caisse
    BusinessHeaderClient.instance.businessId = businessId;
    if (_db.auth.currentUser == null) throw const AuthException('Session expirée');
    // Boutique que la RLS retient pour cette requête : celle de l'en-tête si le compte
    // en est membre, sinon celle du profil
    final effective = await _db.rpc('get_user_business_id');
    if ('$effective' != businessId) await _switchProfile(businessId);
    // Remis à la fin : un _readFrom (espace livreur) arrivé pendant la bascule a pu
    // le changer, et les lectures qui suivent doivent partir sur CETTE boutique
    BusinessHeaderClient.instance.businessId = businessId;
    // Les lectures qui suivent (_ensureActive) n'ont pas à revérifier tout de suite
    _activeId = businessId;
    _activeAt = DateTime.now();
  }

  /// Secours de [activate] et de [_updateBusiness] : bascule le profil du compte
  /// (switch_business, effet sur le web et la caisse) — seulement quand la RLS ne
  /// suit pas l'en-tête de la boutique affichée.
  Future<void> _switchProfile(String businessId) async {
    try {
      await _db.rpc('switch_business', params: {'p_business_id': businessId});
    } on PostgrestException catch (e) {
      // Seul le refus de switch_business (RAISE EXCEPTION → P0001 « pas membre »)
      // veut dire « plus accessible » ; une autre erreur serveur reste passagère.
      if (e.code == 'P0001') {
        throw const PartnerException(
          'Cette boutique n’est plus accessible avec ce compte. Déconnectez-vous puis reconnectez-vous.',
        );
      }
      rethrow;
    }
  }

  /// Abonnement du propriétaire de [businessId]. get_my_subscription lit
  /// l'établissement actif (en-tête x-business-id, sinon users.business_id) : on le
  /// vérifie d'abord, sinon une bascule faite sur le web ou la caisse ferait lire
  /// l'abonnement d'une autre boutique et bloquerait l'espace à tort.
  Future<PartnerSubscription?> subscription(String businessId) async {
    await _ensureActive(businessId, read: true);
    final rows = await _db.rpc('get_my_subscription');
    final first = (rows as List?)?.whereType<Map>().firstOrNull;
    return first == null ? null : PartnerSubscription.fromJson(Map<String, dynamic>.from(first));
  }

  /// Tous les produits, y compris ceux masqués de la boutique.
  Future<List<PartnerProduct>> products(String businessId) async {
    await _ensureActive(businessId, read: true);
    final rows = await _db
        .from('products')
        .select(_productColumns)
        .eq('business_id', businessId)
        .order('name', ascending: true);
    return rows.map(PartnerProduct.fromJson).toList();
  }

  Future<List<PartnerCategory>> categories(String businessId) async {
    await _ensureActive(businessId, read: true);
    final rows = await _db
        .from('categories')
        .select('id, name')
        .eq('business_id', businessId)
        .order('sort_order', ascending: true);
    return rows.map(PartnerCategory.fromJson).toList();
  }

  /// Avant d'écrire : vérifie que la RLS retient bien la boutique affichée ([activate] :
  /// en-tête x-business-id, profil en secours) — l'accès a pu être retiré depuis.
  ///
  /// Lectures ([read]) : vérifié au plus une fois par [_activeTtl] et par boutique —
  /// les lectures lancées ensemble (produits + catégories + abonnement) partagent le
  /// même aller-retour ; entre deux vérifications, l'en-tête x-business-id (migration
  /// 189) garde la RLS sur cette boutique. Écritures : toujours revérifié, pour ne pas
  /// dépendre de la migration 189 — sans elle, une bascule faite ailleurs dans ce
  /// délai ferait refuser la modification (un appel léger quand l'en-tête est retenu).
  Future<void> _ensureActive(String businessId, {bool read = false}) {
    final fresh = read &&
        _activeId == businessId &&
        BusinessHeaderClient.instance.businessId == businessId &&
        _activeAt != null &&
        DateTime.now().difference(_activeAt!) < _activeTtl;
    if (fresh) return Future.value();
    final pending = _activating;
    if (pending != null && _activatingId == businessId) return pending;
    _activatingId = businessId;
    final run = activate(businessId);
    _activating = run;
    return run.whenComplete(() {
      if (identical(_activating, run)) {
        _activating = null;
        _activatingId = null;
      }
    });
  }

  static const _activeTtl = Duration(seconds: 30);
  String? _activeId;
  DateTime? _activeAt;
  Future<void>? _activating;
  String? _activatingId;

  /// Compte livreur : les lectures suivent [businessId] (en-tête x-business-id,
  /// migration 189). Sans switch_business : un livreur n'écrit que par des RPC qui
  /// vérifient elles-mêmes son accès, et le web / la caisse du compte gardent leur
  /// boutique. La boutique gérée sera revérifiée par la prochaine [_ensureActive].
  void _readFrom(String businessId) {
    BusinessHeaderClient.instance.businessId = businessId;
    _activeId = null;
    _activeAt = null;
  }



  Future<PartnerProduct> create(String businessId, ProductDraft draft) async {
    await _ensureActive(businessId);
    final row = await _db
        .from('products')
        .insert({...draft.toJson(), 'business_id': businessId})
        .select(_productColumns)
        .single();
    final created = PartnerProduct.fromJson(row);
    _log(businessId, 'product.created', created.id, {'name': created.name, 'price': created.price});
    Analytics.partnerAction(PartnerAction.productSaved);
    return created;
  }

  /// Met à jour le produit ; une correction de stock d'un produit déjà suivi passe
  /// aussi en comptabilité (record_stock_adjustment), comme sur le web.
  ///
  /// [before] porte le stock que l'écran a montré : une nouvelle quantité n'est
  /// écrite que si le serveur a toujours celle-là, sinon [StockChanged] (une vente
  /// entre-temps serait effacée et l'écart jamais passé en comptabilité).
  Future<PartnerProduct> update(String businessId, PartnerProduct before, ProductDraft draft) async {
    await _ensureActive(businessId);
    final writesStock = draft.stock != null;
    final guardStock = writesStock && before.trackStock;
    var query = _db
        .from('products')
        .update({...draft.toJson(), 'updated_at': DateTime.now().toUtc().toIso8601String()})
        .eq('id', before.id);
    if (guardStock) {
      query = before.stock == null ? query.isFilter('stock', null) : query.eq('stock', before.stock!);
    }
    final rows = await query.select(_productColumns);
    if (rows.isEmpty) {
      if (guardStock) {
        final current = await _db.from('products').select('stock').eq('id', before.id).maybeSingle();
        if (current != null) throw StockChanged((current['stock'] as num?)?.toInt());
      }
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cette boutique.');
    }
    final updated = PartnerProduct.fromJson(rows.first);

    final changes = <String, Object?>{};
    if (before.price != updated.price) changes['price'] = {'from': before.price, 'to': updated.price};
    if (writesStock && before.stock != updated.stock) {
      changes['stock'] = {'from': before.stock, 'to': updated.stock};
    }
    if (before.trackStock != updated.trackStock) {
      changes['track_stock'] = {'from': before.trackStock, 'to': updated.trackStock};
    }
    _log(businessId, 'product.updated', updated.id, {
      'name': updated.name,
      'fields': draft.toJson().keys.toList(),
      'changes': changes,
      'source': 'elm_boutique_app',
    });

    // Premier renseignement du stock = solde d'ouverture, pas une variation
    // Stock non envoyé : un écart vient des ventes, déjà comptées
    final adjusted = writesStock && before.trackStock && before.stock != null && before.stock != updated.stock;
    if (adjusted) {
      try {
        await _db.rpc('record_stock_adjustment', params: {
          'p_product_id': updated.id,
          'p_qty_before': before.stock ?? 0,
          'p_qty_after': updated.stock ?? 0,
          'p_reason': 'Correction depuis l’app ELM Boutique',
        });
      } catch (_) {
        // Le produit est enregistré ; l'écriture comptable manquante reste visible côté web
      }
    }
    Analytics.partnerAction(PartnerAction.productSaved);
    return updated;
  }

  /// Masquer / réafficher dans la boutique (is_active, comme l'archivage du web).
  Future<void> setVisible(String businessId, PartnerProduct product, bool visible) async {
    await _ensureActive(businessId);
    final rows = await _db
        .from('products')
        .update({'is_active': visible, 'updated_at': DateTime.now().toUtc().toIso8601String()})
        .eq('id', product.id)
        .select('id');
    if (rows.isEmpty) {
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cette boutique.');
    }
    _log(
      businessId,
      visible ? 'product.updated' : 'product.deleted',
      product.id,
      {
        'name': product.name,
        if (visible) 'fields': ['is_active'],
        if (visible) 'changes': {'is_active': {'from': false, 'to': true}},
      },
    );
  }

  /// Photo produit dans le bucket public product-images, même chemin que le web.
  Future<String> uploadImage(String businessId, Uint8List bytes, String extension) async {
    final ext = extension.toLowerCase().replaceAll('jpeg', 'jpg');
    final path = '$businessId/${DateTime.now().millisecondsSinceEpoch}.$ext';
    await _db.storage.from('product-images').uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(upsert: true, contentType: ext == 'png' ? 'image/png' : 'image/jpeg'),
        );
    // Miniature pour les listes : un plus, son échec ne bloque jamais l'enregistrement
    // (les listes chargent alors la photo entière ; le script de rattrapage la crée)
    try {
      final thumb = await makeProductThumbnail(bytes);
      if (thumb != null) {
        await _db.storage.from('product-images').uploadBinary(
              productThumbPath(path),
              thumb,
              fileOptions: const FileOptions(upsert: true, contentType: 'image/jpeg'),
            );
      }
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Miniature produit');
    }
    return _db.storage.from('product-images').getPublicUrl(path);
  }

  // ── Catégories ──────────────────────────────────────────────────────────

  /// Nouvelle catégorie en fin de liste (RLS : admin / owner de l'établissement actif).
  Future<PartnerCategory> createCategory(String businessId, String name, int sortOrder) async {
    await _ensureActive(businessId);
    final rows = await _db
        .from('categories')
        .insert({'business_id': businessId, 'name': name.trim(), 'sort_order': sortOrder})
        .select('id, name');
    if (rows.isEmpty) {
      throw const PartnerException('Création refusée : seul le propriétaire ou un administrateur peut ajouter une catégorie.');
    }
    return PartnerCategory.fromJson(rows.first);
  }

  // ── Clients liés dans l'appli ──────────────────────────────────────────────

  /// Numéros normalisés (ex. 221771234567) des clients liés à la boutique dans
  /// l'appli et pas déliés (client_app_links, migrations 178/199 — lisibles par
  /// les membres de la boutique). Sert à « Inviter mes clients » : les contacts
  /// du téléphone sont comparés à cette liste SUR le téléphone, jamais envoyés.
  ///
  /// Lu par pages : PostgREST coupe chaque réponse au plafond du projet (1 000
  /// lignes par défaut) sans erreur, un `.limit()` plus grand ne suffit pas. Le
  /// total renvoyé avec la première page dit quand tout est lu, quel que soit
  /// ce plafond.
  Future<Set<String>> appLinkedPhones(String businessId) async {
    const page = 1000;
    final phones = <String>{};
    var read = 0;
    while (true) {
      final res = await _db
          .from('client_app_links')
          .select('phone_normalized')
          .eq('business_id', businessId)
          .isFilter('unlinked_at', null)
          .order('id')
          .range(read, read + page - 1)
          .count(CountOption.exact);
      final rows = res.data;
      for (final row in rows) {
        final phone = '${row['phone_normalized'] ?? ''}';
        if (phone.isNotEmpty) phones.add(phone);
      }
      read += rows.length;
      if (rows.isEmpty || read >= res.count) break;
    }
    return phones;
  }

  // ── Commandes en ligne (boutique web + app) ────────────────────────────────

  /// Colonnes arrivées avec une migration (211 à 232), dans l'ordre : tant qu'elle
  /// n'est pas appliquée, la colonne manque (42703) et on relit sans elle.
  static const _recentOrderColumns = [
    'customer_phone2',
    'delivery_fee',
    'handover_check, handover_note',
    'handover_location, handover_distance_m',
    'delivery_fee_open, delivery_fee_set_at',
    'delivery_failed_at, delivery_failed_reason, delivery_failed_note, delivery_failed_count, delivery_arriving_at',
    'client_livreur_label, client_livreur_status',
  ];
  static int _recentOrderCount = _recentOrderColumns.length;

  Future<T> _readOrders<T>(Future<T> Function(String columns) read) async {
    while (true) {
      final count = _recentOrderCount;
      try {
        return await read([_orderColumns, ..._recentOrderColumns.take(count)].join(', '));
      } on PostgrestException catch (e) {
        if (e.code != '42703' || count == 0) rethrow;
        // Deux lectures en parallèle ne retirent la même colonne qu'une fois
        if (_recentOrderCount == count) _recentOrderCount = count - 1;
      }
    }
  }

  static const _orderColumns =
      'id, created_at, status, total, amount_paid, customer_name, customer_phone, '
      'delivery_address, delivery_location, delivery_type, delivery_status, notes, livreur_id, requested_payment_method, '
      'livreur:livreurs!orders_livreur_id_fkey(name, phone), livreur_claim_id, '
      'claim:livreurs!orders_livreur_claim_id_fkey(name), '
      'items:order_items(name, quantity, price, total)';

  /// Taille d'une page de commandes (« Voir plus » dans « Toutes »)
  static const ordersPageSize = 100;

  /// Commandes passées sur la boutique en ligne, les plus récentes d'abord —
  /// même filtre que l'onglet « En ligne » de /orders (source = boutique).
  /// [offset] : page suivante (« Voir plus »).
  Future<List<PartnerOrder>> boutiqueOrders(String businessId, {int limit = ordersPageSize, int offset = 0}) async {
    await _ensureActive(businessId, read: true);
    final rows = await _readOrders((columns) => _db
        .from('orders')
        .select(columns)
        .eq('business_id', businessId)
        .eq('source', 'boutique')
        .order('created_at', ascending: false)
        .order('id')
        .range(offset, offset + limit - 1));
    return rows.map(PartnerOrder.fromJson).toList();
  }

  /// Filtre SQL de [PartnerOrder.needsAction] : pas annulée, et pas encore payée
  /// OU pas encore remise au client. À changer avec needsAction.
  static const _openOrderFilter = 'status.eq.pending,delivery_status.is.null,delivery_status.neq.delivered';

  /// TOUTES les commandes encore à traiter (à encaisser ou à remettre), quel que
  /// soit leur âge : une commande ancienne restée en suspens ne sort jamais de
  /// « À traiter ». Lu par pages (PostgREST coupe chaque réponse à 1 000 lignes
  /// sans erreur).
  Future<List<PartnerOrder>> openBoutiqueOrders(String businessId) async {
    await _ensureActive(businessId, read: true);
    const page = 500;
    final orders = <PartnerOrder>[];
    while (true) {
      final offset = orders.length;
      final rows = await _readOrders((columns) => _db
          .from('orders')
          .select(columns)
          .eq('business_id', businessId)
          .eq('source', 'boutique')
          .inFilter('status', const ['pending', 'paid'])
          .or(_openOrderFilter)
          .order('created_at', ascending: false)
          .order('id')
          .range(offset, offset + page - 1));
      orders.addAll(rows.map(PartnerOrder.fromJson));
      if (rows.length < page) break;
    }
    return orders;
  }

  /// Nombre de commandes à traiter (pastille), sans lire les commandes
  Future<int> openBoutiqueOrderCount(String businessId) async {
    await _ensureActive(businessId, read: true);
    final res = await _db
        .from('orders')
        .select('id')
        .eq('business_id', businessId)
        .eq('source', 'boutique')
        .inFilter('status', const ['pending', 'paid'])
        .or(_openOrderFilter)
        .count(CountOption.exact);
    return res.count;
  }

  Future<PartnerOrder?> boutiqueOrder(String orderId) async {
    final row = await _readOrders((columns) => _db.from('orders').select(columns).eq('id', orderId).maybeSingle());
    return row == null ? null : PartnerOrder.fromJson(row);
  }

  /// Commandes par identifiant (nettoyage des notifications traitées) : la RLS ne
  /// renvoie que celles de la boutique affichée que ce compte voit encore — un
  /// livreur à qui la commande a été retirée ne la reçoit plus.
  Future<Map<String, PartnerOrder>> ordersByIds(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    final rows = await _readOrders((columns) => _db.from('orders').select(columns).inFilter('id', list));
    return {for (final o in rows.map(PartnerOrder.fromJson)) o.id: o};
  }

  /// Statut des rendez-vous par identifiant (nettoyage des notifications traitées)
  Future<Map<String, String>> appointmentStatuses(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    final rows = await _db.from('appointments').select('id, status').inFilter('id', list);
    return {for (final row in rows) '${row['id']}': '${row['status']}'};
  }

  /// État des commandes / rendez-vous des alertes affichées, dans TOUTES les
  /// boutiques du compte (partner_alert_states, migration 209) — pas seulement
  /// la boutique affichée comme [ordersByIds]. Un identifiant absent n'est plus
  /// l'affaire de ce compte (supprimé, accès retiré, confié à un autre livreur).
  /// null : migration 209 absente, à relire par la RLS.
  Future<({Map<String, PartnerOrder> orders, Map<String, String> appointments})?> alertStates(
    Iterable<String> orderIds,
    Iterable<String> appointmentIds,
  ) async {
    final List<dynamic> rows;
    try {
      rows = await _db.rpc('partner_alert_states', params: {
        'p_order_ids': orderIds.toSet().toList(),
        'p_appointment_ids': appointmentIds.toSet().toList(),
      }) as List;
    } on PostgrestException catch (e) {
      // Fonction inconnue de PostgREST (PGRST202) ou de Postgres (42883)
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
    final orders = <String, PartnerOrder>{};
    final appointments = <String, String>{};
    for (final raw in rows.whereType<Map>()) {
      final row = Map<String, dynamic>.from(raw);
      if (row['kind'] == 'appointment') {
        appointments['${row['id']}'] = '${row['status']}';
      } else {
        final order = PartnerOrder.fromJson({...row, 'items': const []});
        orders[order.id] = order;
      }
    }
    return (orders: orders, appointments: appointments);
  }

  /// Problèmes en cours de la boutique, ou le dernier de [orderId] (migration 251).
  /// Vide sans la migration ou sans les droits (propriétaire, admin, manager).
  Future<List<OrderProblem>> orderProblems(String businessId, {String? orderId}) async {
    try {
      final rows = await _db.rpc('shop_order_problems', params: {
        'p_business_id': businessId,
        'p_order_id': orderId,
      }) as List;
      return [for (final row in rows.whereType<Map>()) OrderProblem.fromJson(Map<String, dynamic>.from(row))];
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return const [];
      rethrow;
    }
  }

  Future<void> replyOrderProblem(String orderId, OrderProblemAnswer answer, String? message) async {
    await _db.rpc('reply_order_problem', params: {
      'p_order_id': orderId,
      'p_answer': answer.apiValue,
      'p_message': message,
    });
  }

  /// Parmi [orderIds], ceux dont le problème attend encore une réponse, toutes boutiques
  Future<Set<String>> orderProblemsAwaiting(Iterable<String> orderIds) async {
    final rows = await _db.rpc('order_problems_awaiting', params: {'p_order_ids': orderIds.toSet().toList()}) as List;
    return {for (final id in rows) '$id'};
  }

  /// Encaisse le solde (complete_order_payment, migration 174) : la commande passe
  /// « payée » quand le total est atteint.
  Future<void> collectOrderPayment(PartnerOrder order, String method) async {
    await _db.rpc('complete_order_payment', params: {
      'p_order_id': order.id,
      'p_method': method,
      'p_amount': order.balanceDue,
    });
    Analytics.partnerAction(PartnerAction.orderPaid);
  }

  /// Frais de livraison fixés par la boutique (set_order_delivery_fee, migration 217).
  /// Renvoie false si aucun téléphone du client n'a pu être prévenu.
  Future<bool> setDeliveryFee(String orderId, double fee) async {
    final result = await _db.rpc('set_order_delivery_fee', params: {'p_order_id': orderId, 'p_fee': fee});
    return result is Map && result['client_notified'] == true;
  }

  /// Remise au client : retirée en boutique ou livrée (confirm_order_delivery).
  Future<void> confirmHandOver(String orderId) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) throw const AuthException('Session expirée');
    await _db.rpc('confirm_order_delivery', params: {'p_order_id': orderId, 'p_delivered_by': uid});
    Analytics.partnerAction(PartnerAction.orderHandover);
  }

  /// « Livrée » avec le code du client (confirm_order_handover, migration 213).
  /// Sans [code] ni [noCodeReason] : livre la commande si elle n'a pas de code
  /// (passée avant la migration, retrait), sinon répond qu'il faut le demander.
  Future<HandoverResult> confirmDelivery(String orderId, {String? code, String? noCodeReason}) async {
    try {
      final result = await _db.rpc('confirm_order_handover', params: {
        'p_order_id': orderId,
        'p_code': code,
        'p_no_code_reason': noCodeReason,
      });
      final handover = HandoverResult.fromJson(Map<String, dynamic>.from(result as Map));
      if (handover.done) Analytics.partnerAction(PartnerAction.orderHandover);
      return handover;
    } on PostgrestException catch (e) {
      // Migration 213 absente : « Livrée » sans code, comme avant
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
      await confirmHandOver(orderId);
      return const HandoverResult(done: true);
    }
  }

  /// Compte connecté (choix gardés par livreur sur le téléphone)
  String? get userId => _db.auth.currentUser?.id;

  /// Où était le livreur à « Livrée » (record_handover_location, migration 215).
  /// Un plus : un échec (réseau, migration absente) ne remet pas la livraison en cause.
  Future<void> recordHandoverLocation(String orderId, DeliveryPoint point, double accuracy) async {
    try {
      await _db.rpc('record_handover_location', params: {
        'p_order_id': orderId,
        'p_latitude': point.latitude,
        'p_longitude': point.longitude,
        'p_accuracy_m': accuracy,
      });
    } catch (_) {}
  }

  // ── Livraison (migration 204) ──────────────────────────────────────────────

  /// Livreurs actifs de la boutique, pour « Attribuer au livreur »
  Future<List<PartnerLivreur>> activeLivreurs(String businessId) async {
    final rows = await _db
        .from('livreurs')
        .select('id, name, phone, user_id')
        .eq('business_id', businessId)
        .eq('is_active', true)
        .order('name');
    return rows.map(PartnerLivreur.fromJson).toList();
  }

  /// Attribue (ou retire, null) le livreur : la commande passe « À livrer »
  Future<void> assignLivreur(String orderId, String? livreurId) async {
    await _db.rpc('assign_order_livreur', params: {'p_order_id': orderId, 'p_livreur_id': livreurId});
    if (livreurId != null) Analytics.partnerAction(PartnerAction.livreurAssigned);
  }

  /// « Préparer pour livraison » (start_order_picking) : la commande est prête à
  /// être attribuée au livreur
  Future<void> prepareDelivery(String orderId) async {
    await _db.rpc('start_order_picking', params: {'p_order_id': orderId});
    Analytics.partnerAction(PartnerAction.orderPreparing);
  }

  /// « Démarrer la livraison » (livreur) : la commande passe « En cours de livraison »
  Future<void> startDelivery(String orderId) async {
    await _db.rpc('start_order_delivery', params: {'p_order_id': orderId});
    Analytics.partnerAction(PartnerAction.deliveryStarted);
  }

  /// « Non livrée » (migration 218) : la boutique et le client sont prévenus
  Future<void> reportDeliveryFailed(String orderId, String reason, String note) async {
    await _db.rpc('report_delivery_failed', params: {'p_order_id': orderId, 'p_reason': reason, 'p_note': note});
  }

  /// La boutique relance une livraison non aboutie : le livreur est prévenu
  Future<void> relaunchDelivery(String orderId) async {
    await _db.rpc('relaunch_order_delivery', params: {'p_order_id': orderId});
  }

  /// « J'arrive ». Renvoie false si aucun téléphone du client ne peut être prévenu.
  Future<bool> announceArrival(String orderId) async =>
      await _db.rpc('announce_delivery_arrival', params: {'p_order_id': orderId}) == true;

  /// Compte livreur : commandes attribuées à ses fiches livreur — à sortir, en
  /// route, ou livrées depuis 24 h. La RLS ne lui renvoie que les siennes.
  Future<List<PartnerOrder>> myDeliveries(String businessId) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) throw const AuthException('Session expirée');
    // La RLS des commandes ne montre que la boutique active : celle affichée ici,
    // pas users.business_id (autre boutique du livreur, ou boutique qu'il gère)
    _readFrom(businessId);
    final mine = await _db.from('livreurs').select('id').eq('business_id', businessId).eq('user_id', uid);
    final ids = [for (final row in mine) '${row['id']}'];
    if (ids.isEmpty) return [];
    final since = DateTime.now().toUtc().subtract(const Duration(hours: 24)).toIso8601String();
    final rows = await _readOrders((columns) => _db
        .from('orders')
        .select(columns)
        .eq('business_id', businessId)
        .inFilter('livreur_id', ids)
        .inFilter('status', ['pending', 'paid'])
        .or('delivery_status.in.(pending,picking,assigned,out_for_delivery),delivered_at.gte.$since')
        .order('created_at', ascending: true)
        .limit(200));
    return rows.map(PartnerOrder.fromJson).toList();
  }

  // ── Argent à remettre par les livreurs (migration 219) ────────────────────

  /// Boutique : livreurs actifs ou qui ont déjà encaissé, avec ce qu'ils doivent
  Future<List<LivreurCash>> livreursCash(String businessId) async {
    final rows = await _db.rpc('livreurs_cash_balances', params: {'p_business_id': businessId}) as List;
    return rows.whereType<Map>().map((r) => LivreurCash.fromJson(Map<String, dynamic>.from(r))).toList();
  }

  // ── Tableau de bord et dépenses (migration 236) ──────────────────────────

  /// Droits « Gestion » du compte, par établissement (migration 239). null : réponse
  /// inconnue (hors ligne, migration absente) — on retombe sur les rôles par défaut.
  Future<Map<String, GestionAccess>?> gestionAccess() async {
    try {
      final rows = await _db.rpc('my_gestion_access');
      return {
        for (final r in (rows as List).whereType<Map>())
          '${r['business_id']}': GestionAccess.fromJson(Map<String, dynamic>.from(r)),
      };
    } on AuthException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Ventes, reste à encaisser, dépenses et meilleures ventes de la période
  Future<PartnerDashboard> dashboard(String businessId, StatsPeriod period) async {
    final compare = period.compareWith;
    if (compare == null) return _dashboard(businessId, period);
    final (data, previous) = await (
      _dashboard(businessId, period),
      // Comparaison illisible : les chiffres s'affichent sans elle
      _dashboard(businessId, compare).then((d) => d.salesTotal).catchError((Object _) => 0.0),
    ).wait;
    return data.comparedTo(compare.label, previous);
  }

  Future<PartnerDashboard> _dashboard(String businessId, StatsPeriod period) async {
    final row = await _db.rpc('partner_dashboard', params: {
      'p_business_id': businessId,
      'p_start': StatsPeriod.iso(period.start),
      'p_end': StatsPeriod.iso(period.end),
    });
    return PartnerDashboard.fromJson(Map<String, dynamic>.from(row as Map));
  }

  /// Dépenses de la période (300 au plus) + total par type
  Future<ExpenseList> expenses(String businessId, StatsPeriod period) async {
    final row = await _db.rpc('list_expenses', params: {
      'p_business_id': businessId,
      'p_start': StatsPeriod.iso(period.start),
      'p_end': StatsPeriod.iso(period.end),
    });
    return ExpenseList.fromJson(Map<String, dynamic>.from(row as Map));
  }

  /// Écriture de dépense (le serveur choisit les comptes selon [category] et [method])
  Future<void> recordExpense({
    required String businessId,
    required String category,
    required double amount,
    required DateTime date,
    required String description,
    required String method,
  }) async {
    await _db.rpc('record_expense', params: {
      'p_business_id': businessId,
      'p_category': category,
      'p_amount': amount,
      'p_date': StatsPeriod.iso(date),
      'p_description': description.isEmpty ? null : description,
      'p_method': method,
    });
    Analytics.partnerAction(PartnerAction.expenseRecorded);
  }

  Future<void> deleteExpense(String entryId) async {
    await _db.rpc('delete_expense', params: {'p_entry_id': entryId});
  }

  /// Compte d'un livreur, ou celui du livreur connecté ([livreurId] null).
  /// null : pas livreur de cette boutique.
  Future<LivreurCash?> livreurCash(String businessId, {String? livreurId}) async {
    final row = await _db.rpc('livreur_cash_statement', params: {
      'p_business_id': businessId,
      if (livreurId != null) 'p_livreur_id': livreurId,
    });
    return row is Map ? LivreurCash.fromJson(Map<String, dynamic>.from(row)) : null;
  }

  /// La boutique a reçu [amount] ; avec un motif : correction, sans argent reçu.
  /// Refusé si le montant dû a changé depuis l'affichage.
  Future<void> settleLivreurCash(LivreurCash cash, double amount, String? correctionReason) async {
    await _db.rpc('settle_livreur_cash', params: {
      'p_livreur_id': cash.livreurId,
      'p_amount': amount,
      'p_balance': cash.balance,
      'p_correction_reason': correctionReason,
    });
  }

  /// La boutique paie au livreur ce qu'elle lui doit (solde négatif, migration 229).
  /// [method] : cash ou mobile_money. Refusé si le montant dû a changé depuis l'affichage.
  Future<void> payLivreur(LivreurCash cash, double amount, String method) async {
    await _db.rpc('pay_livreur', params: {
      'p_livreur_id': cash.livreurId,
      'p_amount': amount,
      'p_balance': cash.balance,
      'p_method': method,
    });
  }

  /// Les frais de livraison reviennent à ce livreur (migration 229) ; responsables seulement (RLS)
  Future<void> setLivreurKeepsFee(String livreurId, bool keeps) async {
    final rows =
        await _db.from('livreurs').update({'keeps_delivery_fee': keeps}).eq('id', livreurId).select('id');
    if (rows.isEmpty) {
      throw const PartnerException('Modification refusée : seuls le propriétaire et les responsables peuvent la faire.');
    }
  }

  /// Paiement déclaré hors espèces par le livreur, en réalité reçu en espèces :
  /// il le doit à la boutique (migration 220)
  Future<void> requalifyLivreurPayment(int entryId) =>
      _db.rpc('requalify_livreur_payment', params: {'p_entry_id': entryId});

  // ── ✋ « Je m'en charge » (migration 206) ────────────────────────────────

  /// Commandes à livrer pas encore attribuées (compte livreur). [phone] (7 chiffres
  /// au moins, trouvés n'importe où dans le numéro, migration 207) : seulement
  /// celles de ce numéro de client — la recherche se fait côté serveur, la liste
  /// ne donne jamais les numéros.
  Future<List<ClaimableOrder>> claimableOrders(String businessId, {String? phone}) async {
    final rows = await _db.rpc('livreur_claimable_orders', params: {
      'p_business_id': businessId,
      if (phone != null) 'p_phone': phone,
    }) as List;
    return rows.whereType<Map>().map((r) => ClaimableOrder.fromJson(Map<String, dynamic>.from(r))).toList();
  }

  /// Livreurs de la boutique : compte livreur et appli installée (migration 207),
  /// par identifiant de fiche. Équipe de la boutique uniquement.
  Future<Map<String, LivreurAppStatus>> livreursAppStatus(String businessId) async {
    final rows = await _db.rpc('livreurs_app_status', params: {'p_business_id': businessId}) as List;
    return {
      for (final r in rows.whereType<Map>())
        '${r['livreur_id']}': LivreurAppStatus(hasAccount: r['has_account'] == true, hasApp: r['has_app'] == true),
    };
  }

  /// Code livreur ELM du compte connecté (« LV-7K3Q9P », migration 230) ; null s'il
  /// n'est livreur nulle part ou si la migration n'est pas appliquée. Erreur réseau : lève.
  Future<String?> myLivreurCode() async {
    final row = await _db.rpc('my_livreur_profile');
    return row is Map ? row['code'] as String? : null;
  }

  // ── Livreur de plusieurs boutiques (migration 231) ───────────────────────

  /// Boutiques où le compte connecté est livreur actif, d'après son profil ELM ;
  /// null : migration 230 absente ou pas de profil (on garde la liste connue).
  Future<List<PartnerBusiness>?> myLivreurShops() async {
    try {
      final row = await _db.rpc('my_livreur_profile');
      if (row is! Map) return null;
      return [
        for (final b in (row['businesses'] as List? ?? const []).whereType<Map>())
          PartnerBusiness(
            id: '${b['id']}',
            name: (b['name'] as String?) ?? 'Boutique',
            role: 'livreur',
            currency: (b['currency'] as String?) ?? 'XOF',
          ),
      ];
    } on PostgrestException {
      return null;
    }
  }

  /// Livraisons du livreur dans TOUTES ses boutiques, en une lecture (sans basculer
  /// l'en-tête x-business-id). Clé : id de la boutique. null : migration 231 absente.
  ///
  /// [guestShop] : boutique où il n'est pas dans l'équipe, qui lui a confié une
  /// commande parce que le client l'a choisi (migration 232) ; null sinon.
  Future<List<(String businessId, PartnerOrder order, PartnerBusiness? guestShop)>?> myDeliveriesAllShops() async {
    final Object? rows;
    try {
      rows = await _db.rpc('livreur_my_deliveries');
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
    return [
      for (final r in (rows as List? ?? const []).whereType<Map>())
        (
          '${r['business_id']}',
          PartnerOrder.fromJson(Map<String, dynamic>.from(r)),
          r['guest'] == true
              ? PartnerBusiness(
                  id: '${r['business_id']}',
                  name: (r['business_name'] as String?) ?? 'Boutique',
                  role: 'guest',
                  currency: (r['currency'] as String?) ?? 'XOF',
                )
              : null,
        ),
    ];
  }

  /// Boutiques qui demandent à rattacher ce livreur (code ELM) ; vide sans la migration 231
  Future<List<LivreurLinkRequest>> myLinkRequests() async {
    try {
      final rows = await _db.rpc('my_livreur_link_requests') as List;
      return rows.whereType<Map>().map((r) => LivreurLinkRequest.fromJson(Map<String, dynamic>.from(r))).toList();
    } on PostgrestException {
      return const [];
    }
  }

  Future<void> answerLinkRequest(String requestId, bool accept) async {
    await _db.rpc('answer_livreur_link_request', params: {'p_request_id': requestId, 'p_accept': accept});
  }

  /// Commandes où un client a choisi ce livreur (migration 232) ; vide sans elle
  Future<List<ClientLivreurRequest>> clientLivreurRequests() async {
    try {
      final rows = await _db.rpc('livreur_client_requests') as List;
      return rows.whereType<Map>().map((r) => ClientLivreurRequest.fromJson(Map<String, dynamic>.from(r))).toList();
    } on PostgrestException {
      return const [];
    }
  }

  /// Livreur : ✋ d'accord pour livrer (true) ou refus (false)
  Future<void> respondClientLivreur(String orderId, bool accept) async {
    await _db.rpc('respond_client_livreur', params: {'p_order_id': orderId, 'p_accept': accept});
  }

  /// Boutique : confie la commande (payée, main levée) au livreur choisi par le client
  Future<void> assignClientLivreur(String orderId) async {
    await _db.rpc('assign_client_livreur', params: {'p_order_id': orderId});
  }

  /// Boutique : écarte le choix du client et livre avec ses propres livreurs
  Future<void> dismissClientLivreur(String orderId) async {
    await _db.rpc('dismiss_client_livreur', params: {'p_order_id': orderId});
  }

  /// ✋ 3 commandes en cours au plus (LIMITE_LIVRAISONS)
  Future<void> claimOrder(String orderId) async {
    await _db.rpc('claim_order_delivery', params: {'p_order_id': orderId});
    Analytics.partnerAction(PartnerAction.orderClaimed);
  }

  Future<void> releaseClaim(String orderId) async {
    await _db.rpc('release_order_claim', params: {'p_order_id': orderId});
  }

  /// Annulation : stock restitué, coupons libérés (cancel_order, migration 174). Refusée si un
  /// paiement a été enregistré depuis l'affichage de [order] (migration 228).
  Future<void> cancelOrder(PartnerOrder order) async {
    await _db.rpc('cancel_order', params: {'p_order_id': order.id, 'p_seen_paid': order.amountPaid});
    Analytics.partnerAction(PartnerAction.orderCancelled);
  }

  // ── Catalogue de prestations (service_catalog / service_categories) ────────

  static const _serviceColumns =
      'id, name, description, price, duration_min, category_id, is_active, '
      'category:service_categories(id, name)';

  /// Toutes les prestations, y compris celles masquées de la vitrine.
  Future<List<PartnerServiceItem>> serviceItems(String businessId) async {
    final rows = await _db
        .from('service_catalog')
        .select(_serviceColumns)
        .eq('business_id', businessId)
        .order('sort_order')
        .order('name');
    return rows.map(PartnerServiceItem.fromJson).toList();
  }

  Future<List<PartnerCategory>> serviceCategories(String businessId) async {
    final rows = await _db
        .from('service_categories')
        .select('id, name')
        .eq('business_id', businessId)
        .order('sort_order')
        .order('name');
    return rows.map(PartnerCategory.fromJson).toList();
  }

  Future<PartnerCategory> createServiceCategory(String businessId, String name, int sortOrder) async {
    await _ensureActive(businessId);
    final row = await _db
        .from('service_categories')
        .insert({'business_id': businessId, 'name': name.trim(), 'sort_order': sortOrder})
        .select('id, name')
        .single();
    return PartnerCategory.fromJson(row);
  }

  Future<void> createServiceItem(String businessId, ServiceItemDraft draft, int sortOrder) async {
    await _ensureActive(businessId);
    final row = await _db
        .from('service_catalog')
        .insert({...draft.toRow(), 'business_id': businessId, 'sort_order': sortOrder, 'is_active': true})
        .select('id')
        .single();
    _log(businessId, 'service_catalog.created', '${row['id']}', {'name': draft.name, 'price': draft.price},
        entityType: 'service_catalog');
    Analytics.partnerAction(PartnerAction.serviceSaved);
  }

  Future<void> updateServiceItem(String businessId, PartnerServiceItem item, ServiceItemDraft draft) async {
    await _ensureActive(businessId);
    final rows = await _db.from('service_catalog').update(draft.toRow()).eq('id', item.id).select('id');
    if (rows.isEmpty) {
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cet établissement.');
    }
    _log(businessId, 'service_catalog.updated', item.id, {'name': draft.name, 'price': draft.price},
        entityType: 'service_catalog');
    Analytics.partnerAction(PartnerAction.serviceSaved);
  }

  /// Masque / remet en ligne (is_active) : une prestation masquée n'est plus proposée
  /// sur la vitrine ni au comptoir, les ordres passés la gardent.
  Future<void> setServiceItemVisible(String businessId, PartnerServiceItem item, bool visible) async {
    await _ensureActive(businessId);
    final rows =
        await _db.from('service_catalog').update({'is_active': visible}).eq('id', item.id).select('id');
    if (rows.isEmpty) {
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cet établissement.');
    }
    _log(businessId, visible ? 'service_catalog.activated' : 'service_catalog.deactivated', item.id,
        {'name': item.name}, entityType: 'service_catalog');
  }

  // ── Alertes de la boutique (migration 186) ──────────────────────────────

  /// Ce téléphone reçoit les alertes de [businessId] (nouvelle demande de rendez-vous)
  Future<void> registerPartnerPushDevice(String businessId, String fcmToken, String platform) => _db.rpc(
        'register_partner_push_device',
        params: {'p_business_id': businessId, 'p_fcm_token': fcmToken, 'p_platform': platform},
      );

  // ── Résumé du matin et « À la une » (migration 260) ─────────────────────

  /// « À la une » proposé par le serveur (_daily_pick_candidates : même choix pour
  /// toute l'équipe et dans le résumé du matin). null : migration 260 absente.
  Future<DailyPick?> dailyPick(String businessId) async {
    try {
      final data = await _db.rpc('daily_pick', params: {'p_business_id': businessId});
      return data is Map ? DailyPick.fromJson(Map<String, dynamic>.from(data)) : null;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
  }

  /// Partage fait depuis l'app ([daily] : depuis la carte « À la une »). Sert la
  /// rotation ; ne bloque jamais le partage (erreurs ignorées).
  Future<void> recordOfferShare(String businessId, OfferKind kind, String id, {bool daily = false}) async {
    try {
      await _db.rpc('record_offer_share', params: {
        'p_business_id': businessId,
        'p_kind': kind.apiValue,
        'p_item_id': id,
        'p_daily': daily,
      });
    } catch (_) {
      // Hors ligne, migration absente : le partage a eu lieu, seule la rotation l'ignore
    }
  }

  /// Résumé du matin activé pour ce compte et cette boutique. null : migration absente.
  Future<bool?> morningSummaryEnabled(String businessId) async {
    try {
      final data = await _db.rpc('morning_summary_enabled', params: {'p_business_id': businessId});
      return data is bool ? data : null;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
  }

  Future<bool> setMorningSummary(String businessId, bool enabled) async {
    final data = await _db.rpc('set_morning_summary', params: {'p_business_id': businessId, 'p_enabled': enabled});
    return data is bool ? data : enabled;
  }

  /// Téléphone d'un livreur, pour son COMPTE (migration 233) : alertes de toutes ses
  /// boutiques, et des clients même sans boutique. Sans la 233 : rien (renvoie false).
  Future<bool> registerLivreurPushDevice(String fcmToken, String platform) async {
    try {
      await _db.rpc('register_livreur_push_device', params: {'p_fcm_token': fcmToken, 'p_platform': platform});
      return true;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return false;
      rethrow;
    }
  }

  // ── Rendez-vous (migration 185) ──────────────────────────────────────────

  /// Demandes en cours et rendez-vous des 60 derniers jours (lecture RLS : membres)
  Future<List<Appointment>> appointments(String businessId) async {
    final since = apiDate(DateTime.now().subtract(const Duration(days: 60)));
    final rows = await _db
        .from('appointments')
        .select('id, token, business_id, service_name, client_name, client_phone, requested_date, '
            'requested_slot, requested_time, client_note, status, scheduled_at, shop_message, created_at')
        .eq('business_id', businessId)
        .or('status.in.(requested,proposed,confirmed),created_at.gte.$since')
        .order('created_at', ascending: false)
        .limit(200);
    return rows.map(Appointment.fromJson).toList();
  }

  /// Réponse de la boutique (respond_appointment) : confirm, propose, decline, done, no_show.
  /// Le client est prévenu (trigger → /api/client-push/appointment-notify).
  Future<void> respondAppointment(String id, String action, {DateTime? scheduledAt, String? message}) async {
    await _db.rpc('respond_appointment', params: {
      'p_appointment_id': id,
      'p_action': action,
      'p_scheduled_at': scheduledAt?.toUtc().toIso8601String(),
      'p_message': message,
    });
    Analytics.partnerAction(PartnerAction.appointmentAnswered);
  }

  // ── Ordres de travail (module Prestations) ─────────────────────────────────

  /// Ordres non clôturés (ni payés ni annulés), plus anciens d'abord : la file d'attente.
  Future<List<PartnerServiceOrder>> openServiceOrders(String businessId) async {
    final rows = await _db
        .from('service_orders')
        .select('*, items:service_order_items(name, quantity)')
        .eq('business_id', businessId)
        .inFilter('status', ['attente', 'en_cours', 'pause', 'termine'])
        .order('created_at', ascending: true)
        .limit(200);
    return rows.map(PartnerServiceOrder.fromJson).toList();
  }

  /// Change le statut (horodatage par le trigger SQL), journalise et prévient le
  /// client (Web Push + app liée), comme OrderDetailPanel sur le web.
  Future<void> setServiceOrderStatus(String businessId, PartnerServiceOrder order, String status) async {
    await _ensureActive(businessId);
    var update = _db.from('service_orders').update({'status': status}).eq('id', order.id);
    if (status == 'annule') {
      // Seulement tel que l'écran l'a montré : un acompte encaissé entre-temps serait compté
      // comme rendu au client sans que personne n'ait dit de le rendre
      update = update.eq('status', order.status).eq('paid_amount', order.paidAmount);
    }
    final List<Map<String, dynamic>> rows;
    try {
      rows = await update.select('id');
    } on PostgrestException catch (e) {
      // Déjà payé ou annulé ailleurs (migration 227)
      if (e.hint == 'service_order_closed') throw ServiceOrderChanged(e.message);
      rethrow;
    }
    if (rows.isEmpty && status == 'annule') {
      throw const ServiceOrderChanged('Ce travail vient de changer (paiement ou statut). Vérifiez-le puis recommencez.');
    }
    if (rows.isEmpty) {
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cet établissement.');
    }
    _log(
      businessId,
      status == 'annule' ? 'service_order.cancelled' : 'service_order.status_updated',
      order.id,
      {'order_number': order.orderNumber, 'status': status, 'source': 'elm_boutique_app'},
      entityType: 'service_order',
    );
    Analytics.partnerAction(PartnerAction.workStatus);
    unawaited(_notifyServiceOrderClient(order.id));
  }

  Future<void> _notifyServiceOrderClient(String serviceOrderId) async {
    final token = _db.auth.currentSession?.accessToken;
    if (token == null) return;
    try {
      await http
          .post(
            Uri.parse('${AppConfig.siteUrl}/api/client-push/notify'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
            body: jsonEncode({'serviceOrderId': serviceOrderId}),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Notification au mieux : le statut est enregistré
    }
  }

  // ── Avis clients (migrations 192-193) ─────────────────────────────────────

  static const reviewsPageSize = 30;

  /// Avis de l'établissement, masqués compris (lecture des membres, RLS)
  Future<List<BusinessReview>> reviews(String businessId, {int offset = 0, bool unansweredOnly = false}) async {
    var query = _db
        .from('business_reviews')
        .select('id, rating, comment, author_name, source, created_at, reply, replied_at, hidden_at, '
            'hidden_reason, reported_at, report_reason, report_resolved_at, held_at')
        .eq('business_id', businessId);
    if (unansweredOnly) query = query.isFilter('reply', null).isFilter('hidden_at', null);
    final rows = await query
        .order('created_at', ascending: false)
        .range(offset, offset + reviewsPageSize - 1);
    return rows.map(BusinessReview.fromJson).toList();
  }

  Future<ReviewSummary> reviewSummary(String businessId) async {
    final data = await _db.rpc('business_review_summary', params: {'p_business_id': businessId});
    return data is Map ? ReviewSummary.fromJson(Map<String, dynamic>.from(data)) : ReviewSummary.empty;
  }

  /// Avis visibles encore sans réponse
  Future<int> unansweredReviewCount(String businessId) async {
    final res = await _db
        .from('business_reviews')
        .select('id')
        .eq('business_id', businessId)
        .isFilter('reply', null)
        .isFilter('hidden_at', null)
        .count(CountOption.exact);
    return res.count;
  }

  /// Signale l'avis à ELM (migration 194) — une fois tranché, il n'est plus re-signalable
  Future<void> reportReview(String reviewId, ReviewReportReason reason, {String? details}) async {
    await _db.rpc('report_business_review', params: {
      'p_review_id': reviewId,
      'p_reason': reason.apiValue,
      'p_details': (details ?? '').trim().isEmpty ? null : details!.trim(),
    });
  }

  /// Réponse publique ; texte vide = réponse retirée. Propriétaire / admin / manager.
  Future<void> replyToReview(String reviewId, String reply) async {
    await _db.rpc('reply_business_review', params: {'p_review_id': reviewId, 'p_reply': reply.trim()});
    if (reply.trim().isNotEmpty) Analytics.partnerAction(PartnerAction.reviewReplied);
  }

  // ── Boutique en ligne ──────────────────────────────────────────────────────

  /// Présence dans l'annuaire de l'app (businesses.directory_listed, migration 156).
  Future<bool> directoryListed(String businessId) async {
    final row = await _db.from('businesses').select('directory_listed').eq('id', businessId).maybeSingle();
    return row?['directory_listed'] != false;
  }

  Future<void> setDirectoryListed(String businessId, bool listed) async {
    await _ensureActive(businessId);
    if (!await _updateBusiness(businessId, {'directory_listed': listed})) {
      throw const PartnerException('Modification refusée : vérifiez vos droits sur cette boutique.');
    }
  }

  /// Profil public affiché sur la vitrine et dans l'annuaire de l'app. Sans la
  /// migration 181 (colonne description absente, 42703), relu sans la description.
  Future<ShopProfile> shopProfile(String businessId) async {
    const base = 'name, phone, address, logo_url, directory_listed';
    // Migrations 181, 211, 212, 214, 216, 264 : relu sans les colonnes qui manquent encore
    const recent = [
      'description',
      'phone2',
      'delivery_fee, delivery_free_from',
      'latitude, longitude',
      'delivery_zones',
      'opening_hours',
    ];
    for (var count = recent.length;; count--) {
      try {
        final row = await _db
            .from('businesses')
            .select([base, ...recent.take(count)].join(', '))
            .eq('id', businessId)
            .single();
        return ShopProfile.fromJson(
          row,
          descriptionSupported: count >= 1,
          phone2Supported: count >= 2,
          deliveryFeeSupported: count >= 3,
          locationSupported: count >= 4,
          deliveryZonesSupported: count >= 5,
          openingHoursSupported: count >= 6,
        );
      } on PostgrestException catch (e) {
        if (e.code != '42703' || count == 0) rethrow;
      }
    }
  }

  /// Nom, téléphone, adresse, description (RLS business_update : owner, ou admin /
  /// manager de l'établissement actif — migration 151).
  Future<void> updateShopProfile(
    String businessId, {
    required String name,
    String? phone,
    String? address,
    String? description,
    bool withDescription = true,
    String? phone2,
    bool withPhone2 = true,
    double? deliveryFee,
    double? deliveryFreeFrom,
    bool withDeliveryFee = false,
    DeliveryPoint? location,
    bool withLocation = false,
    List<DeliveryZone> deliveryZones = const [],
    bool withDeliveryZones = false,
  }) async {
    await _ensureActive(businessId);
    String? clean(String? v) => (v ?? '').trim().isEmpty ? null : v!.trim();
    final patch = <String, Object?>{
      'name': name.trim(),
      'phone': phoneOrNull(phone),
      if (withPhone2) 'phone2': phoneOrNull(phone2),
      'address': clean(address),
      if (withDescription) 'description': clean(description),
      if (withDeliveryFee) ...{'delivery_fee': deliveryFee, 'delivery_free_from': deliveryFreeFrom},
      if (withDeliveryZones)
        'delivery_zones': deliveryZones.isEmpty ? null : [for (final z in deliveryZones) z.toJson()],
      if (withLocation) ...{
        'latitude': location?.toJson()['latitude'],
        'longitude': location?.toJson()['longitude'],
      },
    };
    if (!await _updateBusiness(businessId, patch)) {
      throw const PartnerException('Modification refusée : seuls le propriétaire et les responsables peuvent la faire.');
    }
    _log(businessId, 'business.updated', businessId, {'fields': patch.keys.toList(), 'source': 'elm_boutique_app'},
        entityType: 'business');
  }

  /// Horaires de la semaine (migration 264) ; null = ne plus les afficher.
  Future<void> setOpeningHours(String businessId, OpeningHours? hours) async {
    await _ensureActive(businessId);
    if (!await _updateBusiness(businessId, {'opening_hours': hours?.toJson()})) {
      throw const PartnerException('Modification refusée : seuls le propriétaire et les responsables peuvent la faire.');
    }
    _log(businessId, 'business.updated', businessId, {'fields': ['opening_hours'], 'source': 'elm_boutique_app'},
        entityType: 'business');
  }

  /// Logo dans le bucket public business-logos, même chemin que le web
  /// (uploadBusinessLogo) ; null retire le logo. Renvoie l'URL enregistrée.
  Future<String?> setShopLogo(String businessId, Uint8List? bytes, {String extension = 'jpg'}) async {
    await _ensureActive(businessId);
    String? url;
    if (bytes != null) {
      final ext = extension.toLowerCase().replaceAll('jpeg', 'jpg');
      final path = '$businessId/logo.$ext';
      await _db.storage.from('business-logos').uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(upsert: true, contentType: ext == 'png' ? 'image/png' : 'image/jpeg'),
          );
      // Même chemin à chaque fois : le paramètre force le rafraîchissement des caches
      url = '${_db.storage.from('business-logos').getPublicUrl(path)}?t=${DateTime.now().millisecondsSinceEpoch}';
    }
    if (!await _updateBusiness(businessId, {'logo_url': url})) {
      throw const PartnerException('Modification refusée : seuls le propriétaire et les responsables peuvent la faire.');
    }
    return url;
  }

  /// Modifie la fiche de [businessId] ; false = aucune ligne (droits refusés).
  /// La RLS business_update suit le rôle de la boutique affichée depuis la migration
  /// 258 ; sur un serveur qui lit encore le rôle du profil, un compte qui gère cette
  /// boutique mais pas celle de son profil est refusé : on bascule alors le profil
  /// (switch_business) et on réessaie une fois.
  Future<bool> _updateBusiness(String businessId, Map<String, Object?> patch) async {
    Future<bool> write() async =>
        (await _db.from('businesses').update(patch).eq('id', businessId).select('id')).isNotEmpty;
    if (await write()) return true;
    await _switchProfile(businessId);
    return write();
  }

  /// Journal d'activité (activity_logs), sans jamais bloquer l'écran.
  void _log(
    String businessId,
    String action,
    String entityId,
    Map<String, Object?> metadata, {
    String entityType = 'product',
  }) {
    final user = _db.auth.currentUser;
    _db
        .from('activity_logs')
        .insert({
          'business_id': businessId,
          'user_id': user?.id,
          'user_name': user?.userMetadata?['full_name'],
          'action': action,
          'entity_type': entityType,
          'entity_id': entityId,
          'metadata': metadata,
        })
        .then((_) {}, onError: (_) {});
  }
}

/// Le travail a changé depuis que l'écran l'a chargé : rien n'est enregistré
/// Stock modifié sur le serveur (ventes, autre appareil) depuis l'ouverture du formulaire
class StockChanged extends PartnerException {
  StockChanged(this.current)
      : super('Le stock a changé pendant votre modification (ventes ou autre appareil) : '
            'il est maintenant de ${current ?? 0}. Vérifiez la quantité puis enregistrez à nouveau.');

  /// Stock actuel sur le serveur
  final int? current;
}

class ServiceOrderChanged extends PartnerException {
  const ServiceOrderChanged(super.message);
}

class PartnerException implements Exception {
  const PartnerException(this.message);

  final String message;

  @override
  String toString() => message;
}
