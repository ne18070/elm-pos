import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/appointment.dart';
import '../models/boutique.dart';
import '../models/delivery_point.dart';
import '../models/directory.dart';
import '../models/my_order.dart';
import '../models/tracking.dart';
import '../utils/format.dart';

class RecentBoutique {
  const RecentBoutique({
    required this.id,
    required this.name,
    required this.visitedAt,
    this.logoUrl,
    this.kind = VisitKind.boutique,
  });

  factory RecentBoutique.fromJson(Map<String, dynamic> json) => RecentBoutique(
        id: json['id'] as String,
        name: json['name'] as String,
        logoUrl: json['logo_url'] as String?,
        visitedAt: DateTime.tryParse('${json['visited_at']}') ?? DateTime.now(),
        // Entrées enregistrées avant la 1.1.0 : toujours des boutiques
        kind: json['kind'] == 'service' ? VisitKind.service : VisitKind.boutique,
      );

  final String id;
  final String name;
  final String? logoUrl;
  final DateTime visitedAt;
  final VisitKind kind;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'id': id,
        'name': name,
        'logo_url': logoUrl,
        'visited_at': visitedAt.toIso8601String(),
      };
}

/// Ligne d'un panier gardé sur le téléphone : seulement l'article et la quantité.
/// Prix et stock sont relus dans le catalogue au retour dans la boutique.
class SavedCartLine {
  const SavedCartLine({required this.itemId, required this.quantity, this.variantId, this.name = ''});

  static SavedCartLine? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['item_id'];
    final quantity = json['quantity'];
    if (id is! String || id.isEmpty || quantity is! num || quantity < 1) return null;
    final variant = json['variant_id'];
    return SavedCartLine(
      itemId: id,
      variantId: variant is String ? variant : null,
      quantity: quantity.toInt(),
      name: json['name'] is String ? json['name'] as String : '',
    );
  }

  /// Produit ou prestation
  final String itemId;
  final String? variantId;
  final int quantity;

  /// Nom affiché quand l'article n'a pas pu être remis au panier
  final String name;

  Map<String, Object?> toJson() => {
        'item_id': itemId,
        if (name.isNotEmpty) 'name': name,
        if (variantId != null) 'variant_id': variantId,
        'quantity': quantity,
      };
}

/// Coordonnées saisies à la dernière commande, pour pré-remplir la suivante.
class CustomerDetails {
  const CustomerDetails({required this.name, required this.phone, this.phone2, this.address, this.location});

  factory CustomerDetails.fromJson(Map<String, dynamic> json) => CustomerDetails(
        name: '${json['name'] ?? ''}',
        phone: withCountryCode('${json['phone'] ?? ''}'),
        phone2: phoneOrNull(json['phone2'] as String?),
        address: json['address'] as String?,
        location: DeliveryPoint.fromJson(json['location']),
      );

  final String name;
  final String phone;

  /// Autre numéro à appeler, donné à la dernière commande
  final String? phone2;
  final String? address;

  /// Point de livraison choisi sur la carte à la dernière commande
  final DeliveryPoint? location;

  Map<String, Object?> toJson() => {
        'name': name,
        'phone': phone,
        if (phone2 != null) 'phone2': phone2,
        'address': address,
        if (location != null) 'location': location!.toJson(),
      };
}

/// Demande suivie depuis l'app (jeton de `/track/<jeton>`), affichée dans « Mes suivis ».
class TrackedRequest {
  const TrackedRequest({
    required this.token,
    required this.businessName,
    required this.label,
    required this.createdAt,
    this.fromAccount = false,
  });

  factory TrackedRequest.fromJson(Map<String, dynamic> json) => TrackedRequest(
        token: json['token'] as String,
        businessName: '${json['business_name'] ?? ''}',
        label: '${json['label'] ?? ''}',
        createdAt: DateTime.tryParse('${json['created_at']}') ?? DateTime.now(),
        fromAccount: json['from_account'] == true,
      );

  final String token;
  final String businessName;
  final String label;
  final DateTime createdAt;

  /// Ajouté par la synchro du compte client (boutique liée), pas par l'utilisateur
  /// lui-même : retiré si la boutique est déliée, évincé en premier si la liste déborde.
  final bool fromAccount;

  Map<String, Object?> toJson() => {
        'token': token,
        'business_name': businessName,
        'label': label,
        'created_at': createdAt.toIso8601String(),
        if (fromAccount) 'from_account': true,
      };
}

/// Dernier statut connu d'un suivi (réparation, demande de service), gardé sur le
/// téléphone : « Mon espace » l'affiche tout de suite, même hors ligne, puis le relit.
class TrackedStatus {
  const TrackedStatus({required this.status, required this.label});

  factory TrackedStatus.fromJson(Map<String, dynamic> json) => TrackedStatus(
        status: ServiceStatus.values.asNameMap()[json['s']] ?? ServiceStatus.inconnu,
        label: '${json['l'] ?? ''}',
      );

  final ServiceStatus status;

  /// Libellé du serveur (dossiers : leur propre statut, sans [ServiceStatus])
  final String label;

  /// Payé ou annulé : ne changera plus, inutile de le relire
  bool get isFinal => status == ServiceStatus.paye || status == ServiceStatus.annule;

  Map<String, Object?> toJson() => {'s': status.name, 'l': label};
}

/// Boutique bloquée par l'acheteur : masquée de l'annuaire et des visites récentes.
class BlockedBusiness {
  const BlockedBusiness({
    required this.id,
    required this.name,
    required this.blockedAt,
    this.logoUrl,
    this.reported = false,
  });

  factory BlockedBusiness.fromJson(Map<String, dynamic> json) => BlockedBusiness(
        id: json['id'] as String,
        name: '${json['name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        blockedAt: DateTime.tryParse('${json['blocked_at']}') ?? DateTime.now(),
        reported: json['reported'] == true,
      );

  final String id;
  final String name;
  final String? logoUrl;
  final DateTime blockedAt;

  /// Blocage transmis à l'équipe ELM (report_content) ; renvoyé au prochain lancement sinon.
  final bool reported;

  BlockedBusiness copyWith({bool? reported}) => BlockedBusiness(
        id: id,
        name: name,
        logoUrl: logoUrl,
        blockedAt: blockedAt,
        reported: reported ?? this.reported,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'logo_url': logoUrl,
        'blocked_at': blockedAt.toIso8601String(),
        'reported': reported,
      };
}

/// Genre d'élément de « Mon espace » gardé aussi sur le compte client
/// (client_account_items, migration 199)
enum AccountItemKind { order, tracking, appointment }

/// Élément de « Mon espace » relu depuis le compte client : [meta] est le JSON
/// local de l'élément (MyOrder, TrackedRequest, Appointment)
class AccountItem {
  const AccountItem({required this.kind, required this.token, required this.meta});

  final AccountItemKind kind;
  final String token;
  final Map<String, dynamic> meta;
}

/// Reçoit les ajouts et retraits de « Mon espace » pour les copier sur le
/// compte client (branché par ClientAccount). Appels sans attente : le
/// téléphone reste la source immédiate, le compte suit.
abstract class AccountItemSync {
  void itemSaved(AccountItemKind kind, String token, Map<String, Object?> meta);
  void itemRemoved(AccountItemKind kind, String token);
}

/// Données gardées sur le téléphone. Avec un compte client, « Mon espace »
/// (commandes passées dans l'app, suivis ouverts par lien, rendez-vous) est
/// aussi copié sur le compte, pour le retrouver sur un autre téléphone.
class LocalStore {
  /// Copie sur le compte client (null tant qu'aucun compte n'est branché)
  AccountItemSync? sync;

  static const _recentKey = 'recent_boutiques';
  static const _customerKey = 'customer_details';
  static const _recentMax = 20;
  static const _favoritesKey = 'favorite_businesses';
  static const _favoritesMax = 100;
  static const _hiddenVisitsKey = 'directory_hidden_visits';
  static const _trackedKey = 'tracked_requests';
  static const _trackedMax = 50;
  static const _dismissedKey = 'dismissed_trackings';
  static const _trackedStatusKey = 'tracked_statuses';
  static const _blockedKey = 'blocked_businesses';
  static const _termsKey = 'terms_accepted_version';
  static const _deviceIdKey = 'device_id';
  static const _myOrdersKey = 'my_orders';
  static const _myOrdersMax = 50;
  static const _hiddenOrdersKey = 'hidden_orders';
  static const _appointmentsKey = 'my_appointments';
  static const _nearMeKey = 'directory_near_me';

  /// Envoi de commande sans réponse, par boutique (`<clé>_<businessId>`)
  static const _orderRequestKey = 'order_request';

  // ── Paniers ─────────────────────────────────────────────────────────────
  // Un panier par établissement et par type de visite (produits / prestations),
  // gardé sur le téléphone : retour arrière, lien ouvert ou app fermée ne le
  // vident plus. Oublié après [_cartMaxAge] (prix et envies ont changé).

  static const _cartMaxAge = Duration(days: 30);

  static String _cartKey(String businessId, VisitKind kind) => 'cart_${kind.name}_$businessId';

  Future<List<SavedCartLine>> savedCart(String businessId, VisitKind kind) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _cartKey(businessId, kind);
    final raw = prefs.getString(key);
    if (raw == null) return const [];
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.tryParse('${json['saved_at']}');
      if (savedAt == null || DateTime.now().difference(savedAt) > _cartMaxAge) {
        await prefs.remove(key);
        return const [];
      }
      return [
        for (final line in (json['lines'] as List? ?? const []))
          if (SavedCartLine.fromJson(line) case final saved?) saved,
      ];
    } catch (_) {
      await prefs.remove(key);
      return const [];
    }
  }

  /// Panier vide : retiré du téléphone
  Future<void> saveCart(String businessId, VisitKind kind, List<SavedCartLine> lines) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _cartKey(businessId, kind);
    if (lines.isEmpty) {
      await prefs.remove(key);
      return;
    }
    await prefs.setString(
      key,
      jsonEncode({
        'saved_at': DateTime.now().toIso8601String(),
        'lines': [for (final line in lines) line.toJson()],
      }),
    );
  }

  /// « Près de moi » choisi dans l'annuaire : le choix est gardé, jamais la position
  Future<bool> nearMe() async => (await SharedPreferences.getInstance()).getBool(_nearMeKey) ?? false;

  Future<void> setNearMe(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_nearMeKey, value);
  }

  /// Livreur : position enregistrée à « Livrée » (migration 215). Choix par compte,
  /// ce téléphone peut servir à plusieurs livreurs ; null : pas encore demandé.
  static Future<bool?> handoverLocation(String userId) async =>
      (await SharedPreferences.getInstance()).getBool('livreur_handover_location_$userId');

  static Future<void> setHandoverLocation(String userId, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('livreur_handover_location_$userId', value);
  }

  Future<int> acceptedTermsVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_termsKey) ?? 0;
  }

  Future<void> acceptTerms(int version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_termsKey, version);
  }

  /// Identifiant anonyme de l'installation, joint aux signalements
  /// (regroupe les signalements d'un même téléphone, sans compte).
  Future<String> deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null) return existing;
    final random = Random.secure();
    final id = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await prefs.setString(_deviceIdKey, id);
    return id;
  }

  Future<List<BlockedBusiness>> blockedBusinesses() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_blockedKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => BlockedBusiness.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  Future<bool> isBlocked(String businessId) async =>
      (await blockedBusinesses()).any((b) => b.id == businessId);

  /// Bloque la boutique et la retire des visites récentes (boutique et services).
  Future<void> blockBusiness(BlockedBusiness business) async {
    final blocked = await blockedBusinesses();
    await _saveBlocked([business, ...blocked.where((b) => b.id != business.id)]);
    await _saveRecents((await recentBoutiques()).where((r) => r.id != business.id).toList());
    await _saveFavorites((await favorites()).where((f) => f.id != business.id).toList());
  }

  Future<List<BlockedBusiness>> unblockBusiness(String businessId) async {
    final next = (await blockedBusinesses()).where((b) => b.id != businessId).toList();
    await _saveBlocked(next);
    return next;
  }

  Future<void> markBlockReported(String businessId) async {
    final blocked = await blockedBusinesses();
    await _saveBlocked([
      for (final b in blocked) b.id == businessId ? b.copyWith(reported: true) : b,
    ]);
  }

  Future<void> _saveBlocked(List<BlockedBusiness> blocked) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_blockedKey, jsonEncode(blocked.map((b) => b.toJson()).toList()));
  }

  Future<List<RecentBoutique>> recentBoutiques() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_recentKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => RecentBoutique.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  Future<void> rememberBoutique(BoutiqueInfo info, {VisitKind kind = VisitKind.boutique}) async {
    final current = await recentBoutiques();
    final next = [
      RecentBoutique(
        id: info.id,
        name: info.name,
        logoUrl: info.logoUrl,
        visitedAt: DateTime.now(),
        kind: kind,
      ),
      ...current.where((b) => !(b.id == info.id && b.kind == kind)),
    ].take(_recentMax).toList();
    await _saveRecents(next);
    // Nom ou logo changés par la boutique : le favori suit
    final favs = await favorites();
    if (favs.any((f) => f.id == info.id && (f.name != info.name || f.logoUrl != info.logoUrl))) {
      await _saveFavorites([
        for (final f in favs)
          f.id == info.id
              ? RecentBoutique(id: f.id, name: info.name, logoUrl: info.logoUrl, visitedAt: f.visitedAt, kind: f.kind)
              : f,
      ]);
    }
  }

  // ── Boutiques sorties de l'annuaire (migration 237) ─────────────────────
  // Récentes et favorites masquées tant qu'elles ne sont plus dans l'annuaire
  // (retirées, suspendues, sans offre…) — pas oubliées : elles peuvent revenir.
  // Gardé ici pour ne pas les réafficher au lancement, avant la vérification.

  /// Clé d'une visite : une même boutique peut être récente en vitrine et en prestations
  static String visitKey(String businessId, VisitKind kind) => '${kind.name}:$businessId';

  Future<Set<String>> hiddenVisits() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_hiddenVisitsKey) ?? const <String>[]).toSet();
  }

  Future<void> saveHiddenVisits(Set<String> keys) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenVisitsKey, keys.toList());
  }

  /// Établissements supprimés : retirés des récents et des favoris pour de bon
  Future<void> forgetBusinesses(Set<String> businessIds) async {
    if (businessIds.isEmpty) return;
    await _saveRecents((await recentBoutiques()).where((r) => !businessIds.contains(r.id)).toList());
    await _saveFavorites((await favorites()).where((f) => !businessIds.contains(f.id)).toList());
  }

  Future<List<RecentBoutique>> forgetBoutique(RecentBoutique visit) async {
    final next = (await recentBoutiques())
        .where((b) => !(b.id == visit.id && b.kind == visit.kind))
        .toList();
    await _saveRecents(next);
    return next;
  }

  // ── Favoris ─────────────────────────────────────────────────────────────
  // Sur le téléphone seulement (pas de compte nécessaire), même forme que les
  // visites récentes : visitedAt = date d'ajout. Le plus récent en premier.

  Future<List<RecentBoutique>> favorites() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_favoritesKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => RecentBoutique.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  Future<bool> isFavorite(String businessId, VisitKind kind) async =>
      (await favorites()).any((f) => f.id == businessId && f.kind == kind);

  Future<void> addFavorite(BoutiqueInfo info, VisitKind kind) async {
    final current = await favorites();
    await _saveFavorites([
      RecentBoutique(id: info.id, name: info.name, logoUrl: info.logoUrl, visitedAt: DateTime.now(), kind: kind),
      ...current.where((f) => !(f.id == info.id && f.kind == kind)),
    ].take(_favoritesMax).toList());
  }

  /// Retire le favori ; renvoie la liste à jour
  Future<List<RecentBoutique>> removeFavorite(String businessId, VisitKind kind) async {
    final next = (await favorites()).where((f) => !(f.id == businessId && f.kind == kind)).toList();
    await _saveFavorites(next);
    return next;
  }

  /// Remet un favori retiré à sa place (« Annuler »)
  Future<List<RecentBoutique>> restoreFavorite(RecentBoutique favorite, int index) async {
    final current = (await favorites()).where((f) => !(f.id == favorite.id && f.kind == favorite.kind)).toList();
    // Borné à la longueur actuelle : la liste a pu raccourcir depuis le retrait
    // (autre favori retiré entre-temps) — insert() au-delà lèverait une RangeError
    final next = (current..insert(index.clamp(0, current.length), favorite)).take(_favoritesMax).toList();
    await _saveFavorites(next);
    return next;
  }

  Future<void> _saveFavorites(List<RecentBoutique> favorites) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_favoritesKey, jsonEncode(favorites.map((f) => f.toJson()).toList()));
  }

  Future<void> _saveRecents(List<RecentBoutique> recents) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_recentKey, jsonEncode(recents.map((b) => b.toJson()).toList()));
  }

  Future<CustomerDetails?> customerDetails() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_customerKey);
    if (raw == null) return null;
    try {
      return CustomerDetails.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } on FormatException {
      return null;
    }
  }

  Future<void> saveCustomerDetails(CustomerDetails details) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_customerKey, jsonEncode(details.toJson()));
  }

  /// Identifiant de l'envoi en cours vers cette boutique (migration 255) : gardé jusqu'à
  /// la réponse du serveur, même si l'écran ou l'app est fermé entre-temps — renvoyer la
  /// commande après une coupure ne la crée pas deux fois. Oublié après une heure : une
  /// commande passée plus tard est une nouvelle commande.
  Future<String> orderRequestId(String businessId, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    final key = '${_orderRequestKey}_$businessId';
    final saved = (prefs.getString(key) ?? '').split('|');
    if (saved.length == 2) {
      final since = DateTime.tryParse(saved[1]);
      if (since != null && at.difference(since).abs() < const Duration(hours: 1)) return saved[0];
    }
    final id = newRequestId();
    await prefs.setString(key, '$id|${at.toIso8601String()}');
    return id;
  }

  /// Réponse reçue : la prochaine commande sera une nouvelle commande
  Future<void> clearOrderRequest(String businessId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('${_orderRequestKey}_$businessId');
  }

  /// Identifiant d'envoi (UUID v4) : le serveur reconnaît un renvoi après une coupure
  static String newRequestId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// Commandes passées depuis ce téléphone (plus récentes d'abord).
  Future<List<MyOrder>> myOrders() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_myOrdersKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => MyOrder.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  /// Ajoute une commande passée dans l'app, ou met à jour celle de même clé
  /// (statut relu par jeton) sans la déplacer.
  Future<void> saveMyOrder(MyOrder order) async {
    final current = await myOrders();
    final index = current.indexWhere((o) => o.key == order.key);
    final next = index < 0 ? [order, ...current] : ([...current]..[index] = order);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _myOrdersKey,
      jsonEncode(next.take(_myOrdersMax).map((o) => o.toJson()).toList()),
    );
    // Nouvelle commande seulement : son statut est relu par jeton sur tout téléphone
    final token = order.token;
    if (index < 0 && order.placedInApp && token != null) {
      sync?.itemSaved(AccountItemKind.order, token, orderMeta(order));
    }
  }

  /// JSON d'une commande pour le compte : 5 articles au plus (taille bornée
  /// côté serveur), le détail complet se relit par le jeton
  static Map<String, Object?> orderMeta(MyOrder order) {
    final json = order.toJson();
    final items = json['items'];
    if (items is List && items.length > 5) json['items'] = items.take(5).toList();
    return json;
  }

  /// Rendez-vous demandés depuis ce téléphone (dernier état connu)
  Future<List<Appointment>> myAppointments() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_appointmentsKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => Appointment.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  /// Ajoute ou met à jour (même jeton) ; 30 au plus, les plus récents
  Future<void> saveAppointment(Appointment appointment) async {
    final current = await myAppointments();
    final index = current.indexWhere((a) => a.token == appointment.token);
    final next = index < 0 ? [appointment, ...current] : ([...current]..[index] = appointment);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_appointmentsKey, jsonEncode(next.take(30).map((a) => a.toJson()).toList()));
    if (index < 0) sync?.itemSaved(AccountItemKind.appointment, appointment.token, appointment.toJson());
  }

  Future<void> forgetAppointment(String token) async {
    final current = await myAppointments();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _appointmentsKey,
      jsonEncode(current.where((a) => a.token != token).map((a) => a.toJson()).toList()),
    );
    sync?.itemRemoved(AccountItemKind.appointment, token);
  }

  /// Commandes retirées de « Mon espace » par le client (clé MyOrder.key)
  Future<Set<String>> hiddenOrders() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_hiddenOrdersKey) ?? const []).toSet();
  }

  Future<void> hideOrder(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final hidden = prefs.getStringList(_hiddenOrdersKey) ?? <String>[];
    if (hidden.contains(key)) return;
    // Les plus anciennes sortent : la liste du serveur est plafonnée de toute façon
    await prefs.setStringList(_hiddenOrdersKey, [key, ...hidden].take(200).toList());
    // Commande passée dans l'app : sa clé est son jeton (sans effet sinon)
    sync?.itemRemoved(AccountItemKind.order, key);
  }

  Future<List<TrackedRequest>> trackedRequests() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_trackedKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => TrackedRequest.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } on FormatException {
      return [];
    }
  }

  /// Mémorise un suivi consulté et renvoie l'entrée gardée. Nouveau : en tête de
  /// liste. Déjà suivi : nom et référence mis à jour À SA PLACE, sans changer sa
  /// date — « Mon espace » montre le jour de la demande, pas celui de la dernière
  /// consultation. [knownDate] : [request.createdAt] est la date de la demande
  /// lue sur le serveur, elle remplace alors celle gardée (anciennes entrées
  /// datées de leur ouverture).
  ///
  /// Un ordre déjà synchronisé par le compte client le reste (fromAccount) :
  /// l'ouvrir ne doit pas en faire un suivi « utilisateur », que PushService
  /// abonnerait au jeton et qu'une déliaison ne retirerait plus.
  Future<TrackedRequest> rememberTracking(TrackedRequest request, {bool knownDate = false}) async {
    final current = await trackedRequests();
    final index = current.indexWhere((r) => r.token == request.token);
    final previous = index < 0 ? null : current[index];
    final entry = previous == null
        ? request
        : TrackedRequest(
            token: request.token,
            businessName: request.businessName,
            label: request.label,
            createdAt: knownDate ? request.createdAt : previous.createdAt,
            fromAccount: previous.fromAccount,
          );
    final List<TrackedRequest> next;
    if (previous == null) {
      next = [entry, ...current].take(_trackedMax).toList();
    } else {
      next = [...current];
      next[index] = entry;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_trackedKey, jsonEncode(next.map((r) => r.toJson()).toList()));
    // Suivi ouvert par l'utilisateur : les ordres des boutiques liées reviennent
    // déjà par la liaison. Copie du compte mise à jour si la date a été corrigée.
    if (!entry.fromAccount && (previous == null || previous.createdAt != entry.createdAt)) {
      sync?.itemSaved(AccountItemKind.tracking, entry.token, entry.toJson());
    }
    return entry;
  }

  /// Aligne « Mes suivis » sur les ordres du compte client ([requests], renvoyés
  /// par client_app_overview) : ajoute les inconnus sans réordonner ceux déjà
  /// suivis, et retire les suivis synchronisés que le serveur ne renvoie plus
  /// (numéro de l'ordre corrigé, boutique déliée…). Les suivis ouverts par
  /// l'utilisateur lui-même (lien /track) ne sont jamais retirés.
  ///
  /// [aliases] : pour chaque jeton de [requests], les autres jetons du même ordre
  /// (lien WhatsApp, jeton expiré…). Un ordre déjà suivi sous l'un d'eux n'est pas
  /// ajouté une seconde fois : son entrée passe au jeton courant, à sa place.
  ///
  /// [complete] : faux si le serveur a tronqué la liste (plafond de l'overview) —
  /// un suivi absent n'est alors pas forcément sorti du compte, on ne retire rien.
  Future<void> syncAccountTrackings(
    List<TrackedRequest> requests, {
    Map<String, Set<String>> aliases = const {},
    bool complete = true,
  }) async {
    final all = await trackedRequests();
    // Jeton courant ou ancien jeton du même ordre : l'entrée est mise à jour plus bas
    final synced = {for (final r in requests) ...{r.token, ...?aliases[r.token]}};
    final current = complete ? all.where((r) => !r.fromAccount || synced.contains(r.token)).toList() : [...all];
    var changed = current.length != all.length;
    final prefs = await SharedPreferences.getInstance();
    // Retirées à la main de « Mes suivis » : elles ne reviennent pas à la synchro
    final dismissed = {...?prefs.getStringList(_dismissedKey)};
    final known = {...current.map((r) => r.token)};
    final added = <TrackedRequest>[];
    for (final request in requests) {
      final tokens = {request.token, ...?aliases[request.token]};
      if (tokens.any(dismissed.contains) || !known.add(request.token)) continue;
      final index = current.indexWhere((r) => tokens.contains(r.token));
      if (index >= 0) {
        final old = current[index];
        current[index] = TrackedRequest(
          token: request.token,
          businessName: old.businessName,
          label: old.label,
          createdAt: old.createdAt,
          fromAccount: old.fromAccount,
        );
        changed = true;
      } else {
        added.add(request);
      }
    }
    added.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (added.isEmpty && !changed) return;
    // Les suivis existants gardent leur ordre ; si la liste déborde, ce sont les
    // ordres synchronisés les plus anciens qui partent, jamais ceux de l'utilisateur
    final next = [...current, ...added];
    var overflow = next.length - _trackedMax;
    if (overflow > 0) {
      final evictable = next.where((r) => r.fromAccount).toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      final evicted = evictable.take(overflow).map((r) => r.token).toSet();
      next.removeWhere((r) => evicted.contains(r.token));
      overflow = next.length - _trackedMax;
      if (overflow > 0) next.removeRange(next.length - overflow, next.length);
    }
    await prefs.setString(_trackedKey, jsonEncode(next.map((r) => r.toJson()).toList()));
  }

  /// Retire tous les suivis ajoutés par la synchro du compte (compte supprimé,
  /// numéro changé : plus aucune boutique liée).
  Future<void> removeAccountTrackings() async {
    final next = (await trackedRequests()).where((r) => !r.fromAccount).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_trackedKey, jsonEncode(next.map((r) => r.toJson()).toList()));
  }

  /// Retire les suivis ajoutés par la synchro du compte (boutique déliée), sans les
  /// marquer « retirés à la main » : une nouvelle liaison doit pouvoir les ramener.
  /// Les suivis ouverts par l'utilisateur lui-même (lien /track…) restent.
  Future<void> removeTrackings(Set<String> tokens) async {
    if (tokens.isEmpty) return;
    final next = (await trackedRequests()).where((r) => !(r.fromAccount && tokens.contains(r.token))).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_trackedKey, jsonEncode(next.map((r) => r.toJson()).toList()));
  }

  /// Derniers statuts connus des suivis, par jeton
  Future<Map<String, TrackedStatus>> trackedStatuses() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_trackedStatusKey);
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return {};
      return {
        for (final e in map.entries)
          if (e.value is Map) '${e.key}': TrackedStatus.fromJson(Map<String, dynamic>.from(e.value as Map)),
      };
    } on FormatException {
      return {};
    }
  }

  /// Enregistre des statuts relus ; ceux des suivis qui ne sont plus dans la liste partent.
  Future<Map<String, TrackedStatus>> saveTrackedStatuses(Map<String, TrackedStatus> updates) async {
    final known = {for (final r in await trackedRequests()) r.token};
    final next = {
      for (final e in {...await trackedStatuses(), ...updates}.entries)
        if (known.contains(e.key)) e.key: e.value,
    };
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_trackedStatusKey, jsonEncode({for (final e in next.entries) e.key: e.value.toJson()}));
    return next;
  }

  Future<List<TrackedRequest>> forgetTracking(String token) async {
    final next = (await trackedRequests()).where((r) => r.token != token).toList();
    final prefs = await SharedPreferences.getInstance();
    final dismissed = prefs.getStringList(_dismissedKey) ?? [];
    await prefs.setStringList(_dismissedKey, [token, ...dismissed.where((t) => t != token)].take(200).toList());
    await prefs.setString(_trackedKey, jsonEncode(next.map((r) => r.toJson()).toList()));
    sync?.itemRemoved(AccountItemKind.tracking, token);
    return next;
  }

  // ── Compte client : copie de « Mon espace » ─────────────────────────────

  /// Tout ce que ce téléphone peut copier sur le compte (premier envoi après
  /// la création du compte ou l'arrivée sur un compte existant)
  Future<List<({AccountItemKind kind, String token, Map<String, Object?> meta})>> syncableItems() async {
    return [
      for (final o in await myOrders())
        if (o.placedInApp && o.token != null) (kind: AccountItemKind.order, token: o.token!, meta: orderMeta(o)),
      for (final r in await trackedRequests())
        if (!r.fromAccount) (kind: AccountItemKind.tracking, token: r.token, meta: r.toJson()),
      for (final a in await myAppointments()) (kind: AccountItemKind.appointment, token: a.token, meta: a.toJson()),
    ];
  }

  /// Ajoute les éléments du compte absents de ce téléphone (nouveau téléphone,
  /// autre téléphone du compte), sans les renvoyer au compte. Les éléments
  /// déjà présents gardent leur état local. Renvoie le nombre d'ajouts.
  Future<int> restoreAccountItems(List<AccountItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    var added = 0;

    final orders = await myOrders();
    final orderKeys = orders.map((o) => o.key).toSet();
    final hidden = await hiddenOrders();
    final newOrders = <MyOrder>[];
    final trackings = await trackedRequests();
    final trackingTokens = trackings.map((t) => t.token).toSet();
    final dismissed = {...?prefs.getStringList(_dismissedKey)};
    final newTrackings = <TrackedRequest>[];
    final appointments = await myAppointments();
    final appointmentTokens = appointments.map((a) => a.token).toSet();
    final newAppointments = <Appointment>[];

    for (final item in items) {
      try {
        switch (item.kind) {
          case AccountItemKind.order:
            if (orderKeys.contains(item.token) || hidden.contains(item.token)) continue;
            newOrders.add(MyOrder.fromJson(item.meta));
          case AccountItemKind.tracking:
            if (trackingTokens.contains(item.token) || dismissed.contains(item.token)) continue;
            final request = TrackedRequest.fromJson(item.meta);
            // Toujours un suivi « utilisateur » : la liaison n'y est pour rien
            newTrackings.add(TrackedRequest(
              token: item.token,
              businessName: request.businessName,
              label: request.label,
              createdAt: request.createdAt,
            ));
          case AccountItemKind.appointment:
            if (appointmentTokens.contains(item.token)) continue;
            newAppointments.add(Appointment.fromJson(item.meta));
        }
      } catch (_) {
        // meta illisible (version plus récente de l'app) : élément ignoré
      }
    }

    int byDateDesc(DateTime a, DateTime b) => b.compareTo(a);
    if (newOrders.isNotEmpty) {
      final next = [...orders, ...newOrders]..sort((a, b) => byDateDesc(a.createdAt, b.createdAt));
      await prefs.setString(_myOrdersKey, jsonEncode(next.take(_myOrdersMax).map((o) => o.toJson()).toList()));
      added += newOrders.length;
    }
    if (newTrackings.isNotEmpty) {
      final next = [...trackings, ...newTrackings]..sort((a, b) => byDateDesc(a.createdAt, b.createdAt));
      await prefs.setString(_trackedKey, jsonEncode(next.take(_trackedMax).map((r) => r.toJson()).toList()));
      added += newTrackings.length;
    }
    if (newAppointments.isNotEmpty) {
      final next = [...appointments, ...newAppointments]..sort((a, b) => byDateDesc(a.createdAt, b.createdAt));
      await prefs.setString(_appointmentsKey, jsonEncode(next.take(30).map((a) => a.toJson()).toList()));
      added += newAppointments.length;
    }
    return added;
  }

  /// Efface de ce téléphone ce qui appartient au client (déconnexion,
  /// suppression du compte) : coordonnées, commandes, suivis, rendez-vous.
  /// Les boutiques visitées, les favoris et les boutiques bloquées restent : ils
  /// concernent le téléphone, pas le compte.
  /// [keepTokens] : commandes, suivis et rendez-vous à garder (jamais arrivés
  /// sur le compte : ils n'existent que sur ce téléphone).
  Future<void> clearAccountData({Set<String> keepTokens = const {}}) async {
    final prefs = await SharedPreferences.getInstance();
    final orders = keepTokens.isEmpty
        ? const <MyOrder>[]
        : (await myOrders()).where((o) => o.placedInApp && keepTokens.contains(o.token)).toList();
    final trackings = keepTokens.isEmpty
        ? const <TrackedRequest>[]
        : (await trackedRequests()).where((r) => !r.fromAccount && keepTokens.contains(r.token)).toList();
    final appointments = keepTokens.isEmpty
        ? const <Appointment>[]
        : (await myAppointments()).where((a) => keepTokens.contains(a.token)).toList();
    for (final key in [
      _customerKey,
      _myOrdersKey,
      _hiddenOrdersKey,
      _trackedKey,
      _dismissedKey,
      _appointmentsKey,
    ]) {
      await prefs.remove(key);
    }
    if (orders.isNotEmpty) {
      await prefs.setString(_myOrdersKey, jsonEncode(orders.map((o) => o.toJson()).toList()));
    }
    if (trackings.isNotEmpty) {
      await prefs.setString(_trackedKey, jsonEncode(trackings.map((r) => r.toJson()).toList()));
    }
    if (appointments.isNotEmpty) {
      await prefs.setString(_appointmentsKey, jsonEncode(appointments.map((a) => a.toJson()).toList()));
    }
  }
}
