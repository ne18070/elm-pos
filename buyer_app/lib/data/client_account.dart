import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../models/loyalty.dart';
import '../models/my_order.dart';
import '../partner/partner_session.dart';
import '../utils/format.dart';
import 'local_store.dart';
import 'secure_values.dart';

/// Compte client de cette installation (migration 178), sans mot de passe ni OTP.
///
/// L'app génère un secret aléatoire gardé sur le téléphone ; le serveur n'en stocke
/// que le hachage. Le nom et le numéro saisis sont une DÉCLARATION : la vérification
/// se fait au comptoir, quand la boutique scanne le « code client » (QR temporaire)
/// depuis son espace partenaire. Chaque boutique vérifie elle-même son client.
///
/// Tout passe par des RPC `client_app_*` appelées avec la clé anon : la vitrine
/// reste anonyme (les lectures publiques sont réservées au rôle `anon`).
///
/// Compte ELM global (migration 199) : le secret identifie CE téléphone, qui est
/// rattaché à un compte. Un autre téléphone rejoint le compte avec un code de
/// transfert (affiché ici) ou le code de secours (noté par le client) ; les
/// boutiques liées et « Mon espace » le suivent.
class ClientAccount extends ChangeNotifier implements AccountItemSync {
  ClientAccount(this._db, this._store) {
    _store.sync = this;
  }

  /// Instance de l'app (créée dans main.dart)
  static late ClientAccount instance;

  final SupabaseClient _db;
  final LocalStore _store;

  static const _secretKey = 'client_app_secret';
  static const _profileKey = 'client_app_profile';
  static const _sentTokenKey = 'client_app_fcm_sent';
  static const _sentAtKey = 'client_app_fcm_sent_at';

  /// « Mon espace » de ce téléphone déjà copié sur le compte (fait une fois,
  /// puis chaque ajout part au fil de l'eau)
  static const _itemsUploadedKey = 'client_app_items_uploaded';

  /// Ce téléphone a été déconnecté de son compte par le serveur (à montrer au
  /// client jusqu'à ce qu'il se reconnecte, crée un compte ou ferme l'avis)
  static const _disconnectedKey = 'client_app_disconnected_at';

  ClientProfile? _profile;
  bool _loaded = false;
  bool _disconnected = false;

  // Dernier jeton FCM connu (transmis par PushService au lancement et à chaque
  // rotation) : envoyé au compte et utilisé pour couper les notifications à la
  // déconnexion.
  String? _fcmToken;
  String? _platform;

  ClientProfile? get profile => _profile;
  bool get hasAccount => _profile != null;

  /// Le serveur ne connaît plus ce téléphone alors qu'il avait un compte :
  /// récupéré sur un autre téléphone (SMS, code de secours, clé d'accès) ou
  /// compte supprimé ailleurs. Jamais recréé en silence : le client doit le savoir.
  bool get wasDisconnected => _disconnected;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    _disconnected = prefs.getString(_disconnectedKey) != null;
    final raw = prefs.getString(_profileKey);
    if (raw == null || !await _hasSecret()) {
      if (_disconnected) notifyListeners();
      return;
    }
    try {
      _profile = ClientProfile.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } on FormatException {
      _profile = null;
    }
    notifyListeners();
  }

  /// Espace partenaire connecté sur ce téléphone : pas de compte client (ni
  /// création, ni reprise d'un compte existant). Un téléphone est soit celui
  /// d'une boutique, soit celui d'un client.
  static Future<void> assertNoPartnerSession() async {
    if (await PartnerSession.blocksClientAccount()) {
      throw const ClientCodeException(
        'L’espace partenaire est connecté sur ce téléphone. Déconnectez-vous de l’espace partenaire '
        'pour utiliser un compte client.',
      );
    }
  }

  /// Secret de ce téléphone, dans le trousseau / Keystore (jamais dans les sauvegardes).
  /// Illisible pour le moment : [SecureValueUnavailable], et surtout pas un nouveau
  /// secret, qui ferait perdre le compte de ce téléphone.
  Future<String> _secret() async {
    final existing = await SecureValues.read(_secretKey);
    if (existing != null) return existing;
    final random = Random.secure();
    final secret = List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await SecureValues.write(_secretKey, secret);
    return secret;
  }

  /// Un secret existe sur ce téléphone. Illisible pour le moment : supposé présent
  /// (une panne passagère du trousseau ne doit pas faire oublier le compte).
  Future<bool> _hasSecret() async {
    try {
      return await SecureValues.read(_secretKey) != null;
    } on SecureValueUnavailable {
      return true;
    }
  }

  /// Crée le compte ou met à jour le profil. [fcmToken] null = jeton inchangé.
  /// Renvoie le nombre de boutiques déliées : changer de numéro supprime les
  /// liaisons (elles valaient pour l'ancien numéro).
  /// [fromUser] : saisie de l'utilisateur — pré-remplit aussi les formulaires de
  /// commande. Faux pour les mises à jour techniques (jeton, recréation), qui ne
  /// doivent pas écraser des coordonnées modifiées entre-temps dans ces formulaires.
  Future<int> register(
    String name,
    String phone, {
    String? fcmToken,
    String? platform,
    bool fromUser = true,
  }) async {
    phone = withCountryCode(phone);
    if (fcmToken != null) {
      _fcmToken = fcmToken;
      _platform = platform ?? _platform;
    }
    await load();
    // Compte déjà là (profil, jeton) : le serveur ne doit PAS en créer un autre
    // si ce téléphone a été déconnecté entre-temps
    final create = _profile == null;
    if (create) await assertNoPartnerSession();
    final params = <String, dynamic>{
      'p_secret': await _secret(),
      'p_name': name.trim(),
      'p_phone': phone.trim(),
      'p_fcm_token': fcmToken,
      'p_platform': platform,
    };
    dynamic data;
    try {
      data = await _db.rpc('client_app_register', params: {...params, 'p_create': create});
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') {
        // Serveur sans migration 199 : pas de p_create
        data = await _db.rpc('client_app_register', params: params);
      } else if (e.code == 'P0002' && !create) {
        throw await _onDisconnected();
      } else {
        rethrow;
      }
    }
    final profile = ClientProfile(name: name.trim(), phone: phone.trim());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileKey, jsonEncode(profile.toJson()));
    await _clearDisconnected(prefs);
    if (fcmToken != null) {
      await prefs.setString(_sentTokenKey, fcmToken);
      await prefs.setString(_sentAtKey, DateTime.now().toIso8601String());
    }
    if (fromUser) {
      // Pré-remplit aussi les prochaines commandes et demandes de service
      final details = await _store.customerDetails();
      await _store.saveCustomerDetails(
        CustomerDetails(
          name: profile.name,
          phone: profile.phone,
          phone2: details?.phone2,
          address: details?.address,
          location: details?.location,
        ),
      );
    }
    _profile = profile;
    final removed = data is Map && data['links_removed'] is num ? (data['links_removed'] as num).toInt() : 0;
    if (removed > 0) await _store.removeAccountTrackings();
    notifyListeners();
    return removed;
  }

  /// Nouveau jeton FCM (réinstallation, rotation) : transmis au compte s'il existe.
  Future<void> updatePushToken(String fcmToken, String platform) async {
    _fcmToken = fcmToken;
    _platform = platform;
    await load();
    final profile = _profile;
    if (profile == null) return;
    // Appelé à chaque lancement : rien à envoyer si ce jeton est parti il y a
    // moins d'un jour. Renvoyé au moins une fois par jour : le serveur retire un
    // jeton à un compte quand un autre l'enregistre (réinstallation), il faut
    // pouvoir le récupérer s'il a été pris à tort.
    final prefs = await SharedPreferences.getInstance();
    final sentAt = DateTime.tryParse(prefs.getString(_sentAtKey) ?? '');
    if (prefs.getString(_sentTokenKey) == fcmToken &&
        sentAt != null &&
        DateTime.now().difference(sentAt) < const Duration(days: 1)) {
      return;
    }
    try {
      await register(profile.name, profile.phone, fcmToken: fcmToken, platform: platform, fromUser: false);
    } catch (error) {
      debugPrint('Mise à jour du jeton de notification impossible : $error');
    }
  }

  /// Appel d'une RPC du compte. Si le serveur ne connaît plus cet appareil
  /// (no_data_found) alors qu'il avait un compte : déconnexion ([wasDisconnected]),
  /// [ClientCodeException] avec [disconnectedMessage].
  Future<dynamic> _call(String fn, [Map<String, dynamic> extra = const {}]) async {
    Future<dynamic> run() async => _db.rpc(fn, params: {'p_secret': await _secret(), ...extra});
    try {
      return await run();
    } on PostgrestException catch (e) {
      // Compte récupéré par SMS il y a moins de 14 jours (migration 201) :
      // action bloquée, le message du serveur dit jusqu'à quand
      if (e.hint == 'under_watch') throw ClientCodeException(e.message);
      if (e.code != 'P0002' || _profile == null) rethrow;
      // Téléphone inconnu du serveur alors qu'il avait un compte : il a été
      // déconnecté. Surtout pas de nouveau compte vide en silence (la victime
      // d'un SIM swap ne saurait jamais que son compte est ouvert ailleurs).
      throw await _onDisconnected();
    }
  }

  /// Le serveur a déconnecté ce téléphone : plus de notifications, données du
  /// client effacées du téléphone (elles restent sur le compte et reviennent à
  /// la reconnexion), avis gardé pour l'écran « Mon compte client ».
  Future<ClientCodeException> _onDisconnected() async {
    final prefs = await SharedPreferences.getInstance();
    await _forgetPushDevice(prefs);
    await prefs.setString(_disconnectedKey, DateTime.now().toIso8601String());
    _disconnected = true;
    // Ce qui vient du compte part ; ce qui n'y est jamais arrivé reste ici
    await _forgetThisPhone(keepPending: true);
    return const ClientCodeException(disconnectedMessage);
  }

  static const disconnectedMessage =
      'Ce téléphone n’est plus connecté à votre compte client : il a été déconnecté depuis un autre '
      'téléphone, ou le compte a été supprimé. Si ce n’est pas vous, reprenez votre compte avec votre '
      'code de secours ou votre clé d’accès.';

  Future<void> _clearDisconnected(SharedPreferences prefs) async {
    if (!_disconnected && prefs.getString(_disconnectedKey) == null) return;
    await prefs.remove(_disconnectedKey);
    _disconnected = false;
  }

  /// Ce téléphone est-il toujours sur son compte ? Appelé à la réception d'un
  /// push « déconnecté » app ouverte : l'avis s'affiche sans attendre le
  /// prochain appel. Sans compte ou hors ligne : rien.
  Future<void> checkConnection() async {
    await load();
    if (_profile == null) return;
    try {
      await _call('client_app_link_ids');
    } catch (_) {
      // Déconnecté : _call a déjà tout fait (avis, effacement). Réseau : plus tard.
    }
  }

  /// Offres et nouveautés d'ELM (migration 210), refusées par défaut. [enabled]
  /// null : lecture. null en retour : sans compte, hors ligne ou serveur pas à jour.
  Future<bool?> newsOptIn({bool? enabled}) async {
    await load();
    if (_profile == null) return null;
    try {
      return await _call('client_app_news', {'p_enabled': enabled}) as bool?;
    } catch (error) {
      debugPrint('Choix des offres indisponible : $error');
      return null;
    }
  }

  /// Le client a lu l'avis de déconnexion
  Future<void> dismissDisconnected() async {
    await _clearDisconnected(await SharedPreferences.getInstance());
    notifyListeners();
  }

  static Map<String, dynamic> _checked(dynamic data) {
    final map = Map<String, dynamic>.from(data as Map);
    if (map['error'] != null) {
      throw ClientCodeException('${map['message'] ?? 'Code refusé.'}', code: '${map['error']}');
    }
    return map;
  }

  /// Boutiques liées et ordres de travail. Les ordres rejoignent « Mes suivis ».
  Future<ClientOverview> overview() async {
    final data = await _call('client_app_overview');
    final overview = ClientOverview.fromJson(Map<String, dynamic>.from(data as Map));
    await _store.syncAccountTrackings(
      [
        for (final order in overview.orders)
          TrackedRequest(
            token: order.trackingToken,
            businessName: order.businessName,
            label: order.label,
            createdAt: order.createdAt,
            fromAccount: true,
          ),
      ],
      aliases: {for (final order in overview.orders) order.trackingToken: order.knownTokens},
      complete: !overview.truncated,
    );
    return overview;
  }

  /// Commandes des boutiques liées passées avec le numéro du compte (achats en
  /// caisse, commandes en ligne) — migration 182. Sans compte : liste vide ; RPC
  /// absente (migration pas encore appliquée) : liste vide aussi.
  Future<List<MyOrder>> purchases() async {
    await load();
    if (_profile == null) return const [];
    try {
      final data = await _call('client_app_purchases');
      final rows = data is Map ? (data['orders'] as List? ?? const []) : const [];
      return rows.whereType<Map>().map((e) => MyOrder.fromServer(Map<String, dynamic>.from(e))).toList();
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return const [];
      rethrow;
    }
  }

  /// Cartes de fidélité des boutiques liées (migration 184), par numéro du compte.
  /// Sans compte ou RPC absente : liste vide.
  Future<List<LoyaltyCard>> loyalty() async {
    await load();
    if (_profile == null) return const [];
    try {
      final data = await _call('client_app_loyalty');
      final rows = data is Map ? (data['cards'] as List? ?? const []) : const [];
      return rows.whereType<Map>().map((e) => LoyaltyCard.fromJson(Map<String, dynamic>.from(e))).toList();
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return const [];
      rethrow;
    }
  }

  /// Ordre retiré de « Mes suivis » : plus synchronisé ni notifié sur ce téléphone.
  /// Sans compte, rien à faire côté serveur.
  Future<void> forgetOrder(String trackingToken) async {
    await load();
    if (_profile == null) return;
    try {
      await _call('client_app_forget_order', {'p_tracking_token': trackingToken});
    } catch (error) {
      debugPrint('Retrait de l’ordre impossible : $error');
    }
  }

  /// Supprime le compte client : identité, tous ses téléphones, liaisons et
  /// « Mon espace » (serveur), puis tout ce qui appartient au client sur ce
  /// téléphone. Les boutiques gardent leurs propres données.
  Future<void> deleteAccount() async {
    final prefs = await SharedPreferences.getInstance();
    final secret = await SecureValues.read(_secretKey);
    if (secret != null) {
      await _db.rpc('client_app_delete', params: {'p_secret': secret});
    }
    await _forgetPushDevice(prefs);
    await _forgetThisPhone();
  }

  /// Plus aucune notification de suivi, commande ou rendez-vous sur ce
  /// téléphone (abonnements par jeton FCM, hors compte)
  Future<void> _forgetPushDevice(SharedPreferences prefs) async {
    final fcm = _fcmToken ?? prefs.getString(_sentTokenKey);
    if (fcm == null) return;
    try {
      await _db.rpc('client_push_forget_device', params: {'p_fcm_token': fcm});
    } catch (_) {
      // Hors ligne ou migration 199 absente : les abonnements expireront avec leurs jetons
    }
  }

  /// Déconnecte CE téléphone : il quitte le compte et n'en reçoit plus rien ; ce
  /// qui appartient au client est effacé du téléphone. Le compte reste (autres
  /// téléphones, code de secours) et revient en entier à la reconnexion.
  /// Vrai si le compte a été supprimé (dernier téléphone, sans code de secours).
  Future<bool> signOut() async {
    // Ce qui n'est pas encore sur le compte y part d'abord (rien ne se perd)
    try {
      await _uploadItems(force: true);
    } on ClientCodeException {
      // Déjà déconnecté par le serveur : _onDisconnected a tout fait, en gardant
      // ici les éléments jamais arrivés sur le compte. Surtout ne pas les effacer.
      if (_disconnected && _profile == null) return false;
    } catch (_) {
      // Hors ligne : la déconnexion échouera plus bas de toute façon
    }
    final prefs = await SharedPreferences.getInstance();
    final secret = await SecureValues.read(_secretKey);
    var deleted = false;
    if (secret != null) {
      final data = await _db.rpc('client_app_sign_out', params: {'p_secret': secret});
      deleted = data is Map && data['account_deleted'] == true;
    }
    await _forgetPushDevice(prefs);
    await _forgetThisPhone();
    return deleted;
  }

  /// Ce téléphone n'a plus de compte : secret, profil et données du client effacés
  /// [keepPending] : garder les éléments de « Mon espace » jamais arrivés sur le
  /// compte (déconnexion par le serveur : ils n'existent que sur ce téléphone).
  /// Ils repartent sur le prochain compte (création ou reconnexion).
  Future<void> _forgetThisPhone({bool keepPending = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final keep = keepPending
        ? {
            for (final id in prefs.getStringList(_itemsPendingKey) ?? const <String>[])
              if (id.contains('|')) id.substring(id.indexOf('|') + 1),
          }
        : const <String>{};
    await SecureValues.delete(_secretKey);
    for (final key in [_profileKey, _sentTokenKey, _sentAtKey, _itemsUploadedKey, _itemsPendingKey]) {
      await prefs.remove(key);
    }
    await _store.clearAccountData(keepTokens: keep);
    _profile = null;
    notifyListeners();
  }

  /// Rejoint un compte existant avec un code de transfert ou de secours. Ce
  /// téléphone peut être neuf ou avoir déjà son compte (fusionné s'il en était
  /// le seul téléphone). Code refusé : [ClientCodeException].
  Future<void> joinAccount(String code, {String? fcmToken, String? platform}) async {
    await assertNoPartnerSession();
    if (fcmToken != null) {
      _fcmToken = fcmToken;
      _platform = platform ?? _platform;
    }
    final data = await _db.rpc('client_app_join_account', params: {
      'p_secret': await _secret(),
      'p_code': code,
      'p_fcm_token': fcmToken,
      'p_platform': platform,
    });
    await _adoptAccount(_checked(data), fcmToken);
  }

  /// Dernier retour par code de secours ou clé d'accès : des téléphones entrés
  /// par SMS (SIM sans doute détournée) ont été déconnectés (migration 201)
  bool lastJoinSignedOutSmsDevices = false;

  /// Ce téléphone vient de rejoindre un compte (code ou clé d'accès) : profil
  /// gardé, « Mon espace » des deux côtés réuni
  Future<void> _adoptAccount(Map<String, dynamic> result, String? fcmToken) async {
    lastJoinSignedOutSmsDevices = result['signed_out_sms_devices'] == true;
    final raw = result['profile'];
    final json = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    final profile = ClientProfile.fromJson(json);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileKey, jsonEncode(profile.toJson()));
    await _clearDisconnected(prefs);
    if (fcmToken != null) {
      await prefs.setString(_sentTokenKey, fcmToken);
      await prefs.setString(_sentAtKey, DateTime.now().toIso8601String());
    }
    // « Mon espace » de ce téléphone rejoint celui du compte
    await prefs.remove(_itemsUploadedKey);
    final details = await _store.customerDetails();
    await _store.saveCustomerDetails(
      CustomerDetails(
        name: profile.name,
        phone: profile.phone,
        phone2: details?.phone2,
        address: details?.address,
        location: details?.location,
      ),
    );
    _profile = profile;
    notifyListeners();
    try {
      await syncItems();
    } catch (_) {
      // Hors ligne : « Mon espace » se complétera à la prochaine ouverture
    }
  }

  // ── Numéro vérifié par SMS (migration 201) ────────────────────────────────
  // Supabase Auth (fournisseur Twilio) ne sert qu'à PROUVER le numéro : session
  // temporaire sur un client à part, fermée aussitôt. La vitrine reste anonyme
  // (lecture publique réservée au rôle anon) et le compte reste le compte client.

  SupabaseClient? _smsClient;

  SupabaseClient get _sms => _smsClient ??= SupabaseClient(
        AppConfig.supabaseUrl,
        AppConfig.supabaseAnonKey,
        // Session en mémoire seulement, jamais rafraîchie ni gardée
        authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit),
      );

  /// Envoie un code au numéro (format international déduit comme le serveur),
  /// par SMS (Twilio Verify le passe en RCS si le téléphone le gère) ou par
  /// WhatsApp. Même vérification ensuite : le code prouve le numéro.
  Future<void> sendSmsCode(String phone, {bool whatsapp = false}) async {
    final e164 = e164Phone(phone);
    if (e164 == null) throw const ClientCodeException('Numéro incomplet : 9 chiffres au Sénégal (ex. 77 123 45 67).');
    if (isExamplePhone(phone)) throw const ClientCodeException(examplePhoneMessage);
    try {
      await _sms.auth.signInWithOtp(phone: e164, channel: whatsapp ? OtpChannel.whatsapp : OtpChannel.sms);
    } on AuthException catch (e) {
      throw ClientCodeException(whatsapp && !_isRateLimit(e)
          ? 'Envoi par WhatsApp impossible pour ce numéro. Essayez par SMS.'
          : _smsError(e));
    }
  }

  static bool _isRateLimit(AuthException e) {
    final message = e.message.toLowerCase();
    return e.statusCode == '429' || message.contains('rate') || message.contains('seconds');
  }

  Future<void> _checkSmsCode(String phone, String code) async {
    try {
      await _sms.auth.verifyOTP(phone: e164Phone(phone)!, token: code.trim(), type: OtpType.sms);
    } on AuthException catch (e) {
      throw ClientCodeException(_smsError(e));
    }
  }

  Future<void> _endSms() async {
    try {
      await _sms.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // Session en mémoire : elle disparaît de toute façon avec l'app
    }
  }

  static String _smsError(AuthException e) {
    final message = e.message.toLowerCase();
    if (message.contains('expired') || message.contains('invalid')) {
      return 'Code incorrect ou expiré. Vérifiez le SMS, ou demandez un nouveau code.';
    }
    if (e.statusCode == '429' || message.contains('rate') || message.contains('seconds')) {
      return 'Trop de demandes. Patientez une minute avant de redemander un code.';
    }
    return 'SMS indisponible pour le moment. Réessayez plus tard.';
  }

  /// Commande, demande de service ou de rendez-vous passée avec le numéro
  /// vérifié du compte : la boutique est liée au compte (migration 202), sans
  /// scan ni code. Renvoie le nom de la boutique si la liaison vient d'être
  /// créée ; null sinon (déjà liée, déliée par le client, numéro non vérifié ou
  /// différent, hors ligne…), sans jamais lever.
  Future<String?> linkAfterRequest(LinkSource kind, String token) async {
    if (_profile == null) return null;
    try {
      final data = await _call('client_app_link_after_request', {'p_kind': kind.name, 'p_token': token});
      if (data is Map && data['new'] == true) {
        notifyListeners();
        return data['business_name'] as String?;
      }
    } catch (error) {
      debugPrint('Liaison après demande impossible : $error');
    }
    return null;
  }

  Future<String?> linkAfterOrder(String orderToken) => linkAfterRequest(LinkSource.order, orderToken);

  /// Prouve le numéro du compte avec le code reçu par SMS
  Future<void> verifyPhone(String code) async {
    final profile = _profile;
    if (profile == null) throw const ClientCodeException('Créez d’abord votre compte client.');
    await _checkSmsCode(profile.phone, code);
    try {
      _checked(await _sms.rpc('client_app_verify_phone', params: {'p_secret': await _secret()}));
    } finally {
      await _endSms();
    }
  }

  /// Récupère le compte dont ce numéro est vérifié. Renvoie null si c'est fait,
  /// sinon le délai de sécurité restant (un autre téléphone du compte est actif).
  Future<Duration?> recoverBySms(String phone, String code, {String? fcmToken, String? platform}) async {
    await assertNoPartnerSession();
    if (fcmToken != null) {
      _fcmToken = fcmToken;
      _platform = platform ?? _platform;
    }
    await _checkSmsCode(phone, code);
    final Map<String, dynamic> result;
    try {
      result = _checked(await _sms.rpc('client_app_recover_by_phone', params: {
        'p_secret': await _secret(),
        'p_fcm_token': fcmToken,
        'p_platform': platform,
      }));
    } finally {
      await _endSms();
    }
    if (result['pending'] == true) {
      final wait = Duration(seconds: _int(result['wait_seconds']));
      // Même téléphone qui redemande après la fin du délai : la demande déjà
      // en place est mûre (le serveur garde son échéance), on la termine
      if (wait > Duration.zero) return wait;
      await completeRecovery();
      return null;
    }
    await _adoptAccount(result, fcmToken);
    return null;
  }

  static int _int(Object? value) => value is num ? value.toInt() : 0;

  /// Récupération par SMS demandée depuis ce téléphone : en attente (délai
  /// restant), annulée par le compte, ou aucune
  Future<({String status, Duration wait})> recoveryStatus() async {
    if (!await _hasSecret()) return (status: 'none', wait: Duration.zero);
    try {
      final data = await _db.rpc('client_app_recovery_status', params: {'p_secret': await _secret()});
      final map = data is Map ? data : const {};
      return (status: '${map['status'] ?? 'none'}', wait: Duration(seconds: _int(map['wait_seconds'])));
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return (status: 'none', wait: Duration.zero);
      rethrow;
    }
  }

  /// Délai écoulé : ce téléphone rejoint le compte (les autres sont déconnectés)
  Future<void> completeRecovery() async {
    await assertNoPartnerSession();
    final data = await _db.rpc('client_app_complete_recovery', params: {'p_secret': await _secret()});
    await _adoptAccount(_checked(data), _fcmToken);
  }

  /// Côté téléphones du compte : récupération par SMS en attente (null sinon)
  Future<PendingRecovery?> pendingRecovery() async {
    try {
      final data = await _call('client_app_pending_recovery');
      if (data is! Map || data['pending'] != true) return null;
      return PendingRecovery(
        platform: data['platform'] as String?,
        wait: Duration(seconds: _int(data['wait_seconds'])),
      );
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
  }

  /// « Ce n'est pas moi » : annule la récupération, SMS bloqué 7 jours
  Future<void> cancelRecovery() => _call('client_app_cancel_recovery');

  /// État du numéro (vérification, renouvellement, surveillance). null si le
  /// serveur ne le connaît pas (migration 201 absente).
  Future<PhoneStatus?> phoneStatus() async {
    try {
      final data = await _call('client_app_phone_status');
      if (data is! Map) return null;
      return PhoneStatus(
        verified: data['verified'] == true,
        valid: data['valid'] == true,
        renewDue: data['renew_due'] == true,
        smsBlocked: data['sms_blocked_until'] != null,
        watch: Duration(seconds: _int(data['watch_seconds'])),
      );
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return null;
      rethrow;
    }
  }

  // ── Clé d'accès (passkey, migration 200) ──────────────────────────────────
  // Vérifiée par /api/client-app/passkey/* : la clé reste dans le gestionnaire
  // de mots de passe du téléphone (Google, iCloud) et le suit sur un nouveau
  // téléphone. Aucun secret ne quitte le téléphone, seulement des signatures.

  /// Le téléphone sait créer et utiliser des clés d'accès (Android 9+ avec les
  /// services Google, iOS 16+). Faux en cas de doute : l'option n'est pas proposée.
  Future<bool> passkeysAvailable() async {
    try {
      final availability = PasskeyAuthenticator().getAvailability();
      if (defaultTargetPlatform == TargetPlatform.android) {
        return (await availability.android()).hasPasskeySupport;
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return (await availability.iOS()).hasPasskeySupport;
      }
    } catch (error) {
      debugPrint('Clés d’accès indisponibles : $error');
    }
    return false;
  }

  Future<Map<String, dynamic>> _passkeyStep(String step, Map<String, Object?> body) async {
    final response = await http
        .post(
          Uri.parse('${AppConfig.siteUrl}/api/client-app/passkey/$step'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));
    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    } catch (_) {
      data = const {};
    }
    if (response.statusCode >= 400) {
      throw ClientCodeException('${data['error'] ?? 'Clé d’accès indisponible pour le moment.'}');
    }
    return data;
  }

  /// Ajoute une clé d'accès au compte. [name] : pour s'y retrouver dans la liste.
  /// Annulé par le client : [PasskeyAuthCancelledException].
  Future<ClientPasskey> addPasskey(String name) async {
    final secret = await _secret();
    final start = await _passkeyStep('register-options', {'secret': secret});
    final request = RegisterRequestType.fromJson(Map<String, dynamic>.from(start['options'] as Map));
    final credential = await PasskeyAuthenticator().register(request);
    final done = await _passkeyStep('register-verify', {
      'secret': secret,
      'challengeId': start['challengeId'],
      'credential': credential.toJson(),
      'name': name,
    });
    return ClientPasskey.fromJson(Map<String, dynamic>.from(done['passkey'] as Map));
  }

  /// Ce téléphone rejoint le compte de la clé d'accès choisie (proposée par le
  /// gestionnaire du téléphone, ou scannée depuis l'ancien téléphone).
  Future<void> joinWithPasskey({String? fcmToken, String? platform}) async {
    await assertNoPartnerSession();
    if (fcmToken != null) {
      _fcmToken = fcmToken;
      _platform = platform ?? _platform;
    }
    final secret = await _secret();
    final start = await _passkeyStep('login-options', const {});
    final request = AuthenticateRequestType.fromJson(
      Map<String, dynamic>.from(start['options'] as Map),
      // Aussi les clés d'un autre appareil (QR affiché par le téléphone)
      preferImmediatelyAvailableCredentials: false,
    );
    final credential = await PasskeyAuthenticator().authenticate(request);
    final result = await _passkeyStep('login-verify', {
      'secret': secret,
      'challengeId': start['challengeId'],
      'credential': credential.toJson(),
      'fcmToken': fcmToken,
      'platform': platform,
    });
    await _adoptAccount(result, fcmToken);
  }

  Future<List<ClientPasskey>> passkeys() async {
    try {
      final data = await _call('client_app_passkeys');
      final rows = data is Map ? (data['passkeys'] as List? ?? const []) : const [];
      return rows.whereType<Map>().map((e) => ClientPasskey.fromJson(Map<String, dynamic>.from(e))).toList();
    } on PostgrestException catch (e) {
      // Migration 200 pas encore appliquée
      if (e.code == 'PGRST202' || e.code == '42883') return const [];
      rethrow;
    }
  }

  Future<void> deletePasskey(String id) => _call('client_app_delete_passkey', {'p_passkey_id': id});

  /// Nouveau code de secours (remplace le précédent), à noter par le client
  Future<String> recoveryCode() async {
    final data = await _call('client_app_recovery_code');
    return '${(data as Map)['display']}';
  }

  /// Code de transfert vers un autre téléphone (10 minutes, usage unique)
  Future<PairingCode> transferCode() async {
    final data = await _call('client_app_transfer_code');
    return PairingCode.fromJson(Map<String, dynamic>.from(data as Map));
  }

  // ── « Mon espace » sur le compte ──────────────────────────────────────────

  /// Copie sur le compte ce que ce téléphone a (une fois), puis ajoute ici ce
  /// que le compte a en plus. Renvoie le nombre d'éléments ajoutés ici.
  Future<int> syncItems() async {
    await load();
    if (_profile == null) return 0;
    try {
      await _uploadItems();
      final data = await _call('client_app_items');
      final rows = data is Map ? (data['items'] as List? ?? const []) : const [];
      final items = <AccountItem>[];
      for (final row in rows.whereType<Map>()) {
        final kind = AccountItemKind.values.where((k) => k.name == row['kind']).firstOrNull;
        final meta = row['meta'];
        if (kind == null || meta is! Map) continue;
        items.add(AccountItem(kind: kind, token: '${row['token']}', meta: Map<String, dynamic>.from(meta)));
      }
      return await _store.restoreAccountItems(items);
    } on PostgrestException catch (e) {
      // Migration 199 pas encore appliquée : « Mon espace » reste sur le téléphone
      if (e.code == 'PGRST202' || e.code == '42883') return 0;
      rethrow;
    }
  }

  /// Envoie au compte ce que ce téléphone a : tout la première fois (ou [force]),
  /// ensuite seulement les éléments restés en attente (ajoutés hors ligne).
  Future<void> _uploadItems({bool force = false}) async {
    if (_profile == null) return;
    final prefs = await SharedPreferences.getInstance();
    final all = force || prefs.getBool(_itemsUploadedKey) != true;
    final pending = (prefs.getStringList(_itemsPendingKey) ?? const <String>[]).toSet();
    if (!all && pending.isEmpty) return;
    for (final item in await _store.syncableItems()) {
      if (!all && !pending.contains(_pendingId(item.kind, item.token))) continue;
      try {
        await _saveItem(item.kind, item.token, item.meta);
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST202' || e.code == '42883') return;
        // Refusé par le serveur (jeton expiré…) : les autres partent quand même
      }
      // Hors ligne (autre erreur) : remonte, l'envoi reprendra à la prochaine synchro
    }
    if (all) await prefs.setBool(_itemsUploadedKey, true);
    // Éléments en attente qui n'existent plus sur ce téléphone : plus rien à envoyer
    final left = (prefs.getStringList(_itemsPendingKey) ?? const <String>[]).toSet();
    final present = {for (final i in await _store.syncableItems()) _pendingId(i.kind, i.token)};
    final kept = left.intersection(present);
    if (kept.length != left.length) await prefs.setStringList(_itemsPendingKey, kept.toList());
  }

  /// Éléments de « Mon espace » pas encore confirmés par le serveur (ajoutés
  /// hors ligne) : renvoyés à la prochaine synchro, et gardés sur le téléphone
  /// s'il est déconnecté du compte (ils n'existent nulle part ailleurs)
  static const _itemsPendingKey = 'client_app_items_pending';

  static String _pendingId(AccountItemKind kind, String token) => '${kind.name}|$token';

  Future<void> _markPending(AccountItemKind kind, String token, {required bool pending}) async {
    final prefs = await SharedPreferences.getInstance();
    final current = (prefs.getStringList(_itemsPendingKey) ?? const <String>[]).toSet();
    final id = _pendingId(kind, token);
    final changed = pending ? current.add(id) : current.remove(id);
    if (changed) await prefs.setStringList(_itemsPendingKey, current.toList());
  }

  /// Envoi d'un élément : en attente jusqu'à la réponse du serveur. Refus du
  /// serveur (jeton inconnu…) = définitif, plus en attente ; panne réseau = reste.
  Future<void> _saveItem(AccountItemKind kind, String token, Map<String, Object?> meta) async {
    await _markPending(kind, token, pending: true);
    try {
      await _call('client_app_save_item', {'p_kind': kind.name, 'p_token': token, 'p_meta': meta});
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202' && e.code != '42883') await _markPending(kind, token, pending: false);
      rethrow;
    }
    await _markPending(kind, token, pending: false);
  }

  @override
  void itemSaved(AccountItemKind kind, String token, Map<String, Object?> meta) {
    if (_profile == null) return;
    _saveItem(kind, token, meta).catchError((Object error) {
      // Hors ligne : reste en attente, renvoyé à la prochaine synchro
      debugPrint('Copie sur le compte impossible : $error');
      return null;
    });
  }

  @override
  void itemRemoved(AccountItemKind kind, String token) {
    if (_profile == null) return;
    _call('client_app_remove_item', {'p_kind': kind.name, 'p_token': token}).catchError((Object error) {
      debugPrint('Retrait du compte impossible : $error');
      return null;
    });
  }

  /// Identifiants des boutiques liées (appel léger, pour voir arriver une
  /// liaison créée par une commande, migration 202)
  Future<Set<String>> linkIds() async {
    final data = await _call('client_app_link_ids');
    final map = data is Map ? data : const {};
    return {for (final id in (map['ids'] as List? ?? [])) '$id'};
  }

  /// Délie une boutique : ses ordres ne sont plus notifiés (le serveur ne trouve
  /// plus la liaison) et leurs jetons de suivi, renvoyés, sont retirés tout de
  /// suite de « Mes suivis » sans attendre la prochaine synchro.
  Future<void> unlink(String linkId) async {
    final data = await _call('client_app_unlink', {'p_link_id': linkId});
    final tokens = data is Map ? (data['tracking_tokens'] as List? ?? []) : const [];
    await _store.removeTrackings({for (final t in tokens) '$t'});
  }
}

class ClientProfile {
  const ClientProfile({required this.name, required this.phone});

  factory ClientProfile.fromJson(Map<String, dynamic> json) =>
      ClientProfile(name: '${json['name'] ?? ''}', phone: withCountryCode('${json['phone'] ?? ''}'));

  final String name;
  final String phone;

  Map<String, Object?> toJson() => {'name': name, 'phone': phone};
}

/// Numéro au format international (+221771234567) pour l'envoi du SMS, déduit
/// comme public.normalize_phone : chiffres seulement, 00 retiré, numéro
/// sénégalais à 9 chiffres (7x / 3x) préfixé de 221. Null si trop court.
String? e164Phone(String phone) {
  var digits = phone.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('00')) digits = digits.substring(2);
  if (digits.length == 9 && RegExp(r'^[37]').hasMatch(digits)) digits = '221$digits';
  return digits.length < 8 ? null : '+$digits';
}

/// Ce qui a déclenché la liaison automatique (migrations 202 et 203) :
/// commande, demande de service ou de rendez-vous passée dans l'app, ou lien de
/// suivi /track d'un ordre de travail créé au comptoir (jusqu'à 30 jours)
enum LinkSource { order, service, appointment, tracking }

/// Numéro du compte vu par le serveur (migration 201)
class PhoneStatus {
  const PhoneStatus({
    required this.verified,
    required this.valid,
    required this.renewDue,
    required this.smsBlocked,
    required this.watch,
  });

  /// Prouvé par SMS (au moins une fois, pour le numéro actuel)
  final bool verified;

  /// Vérification de moins de 180 jours : suffit pour retrouver le compte
  final bool valid;

  /// Plus de 150 jours : à reconfirmer (un numéro peut être réattribué)
  final bool renewDue;

  /// Récupération par SMS bloquée (annulée récemment, ou retour par code de secours)
  final bool smsBlocked;

  /// Récupéré par SMS il y a moins de 14 jours : temps de surveillance restant
  final Duration watch;
}

/// Récupération par SMS en attente sur le compte, vue d'un de ses téléphones
class PendingRecovery {
  const PendingRecovery({required this.wait, this.platform});

  /// 'android' / 'ios' : le téléphone qui récupère
  final String? platform;

  /// Délai avant que la récupération aboutisse
  final Duration wait;
}

/// Clé d'accès du compte (migration 200)
class ClientPasskey {
  const ClientPasskey({
    required this.id,
    required this.name,
    required this.backedUp,
    required this.createdAt,
    this.lastUsedAt,
  });

  factory ClientPasskey.fromJson(Map<String, dynamic> json) => ClientPasskey(
        id: '${json['id']}',
        name: '${json['name'] ?? 'Clé d’accès'}',
        backedUp: json['backed_up'] == true,
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        lastUsedAt: DateTime.tryParse('${json['last_used_at'] ?? ''}')?.toLocal(),
      );

  final String id;
  final String name;

  /// Synchronisée par le gestionnaire (Google, iCloud) : suit le client sur un
  /// nouveau téléphone. Sinon, elle ne vit que sur le téléphone qui l'a créée.
  final bool backedUp;
  final DateTime createdAt;
  final DateTime? lastUsedAt;
}

class PairingCode {
  const PairingCode({required this.code, required this.expiresAt});

  /// L'expiration est calculée depuis l'horloge locale et la durée renvoyée par le
  /// serveur : comparer `expires_at` à une horloge de téléphone décalée rendait le
  /// code faux (régénéré en boucle, ou affiché alors que déjà refusé).
  factory PairingCode.fromJson(Map<String, dynamic> json) {
    final ttl = json['ttl_seconds'] is num ? (json['ttl_seconds'] as num).toInt() : 600;
    // Marge pour la latence réseau : le code est renouvelé un peu avant le serveur
    return PairingCode(
      code: '${json['code']}',
      expiresAt: DateTime.now().add(Duration(seconds: ttl > 15 ? ttl - 10 : ttl)),
    );
  }

  final String code;
  final DateTime expiresAt;

  /// « ABCD-EFGH » : plus facile à lire et à recopier
  String get display => code.length == 8 ? '${code.substring(0, 4)}-${code.substring(4)}' : code;
}

class ClientLink {
  const ClientLink({
    required this.id,
    required this.businessName,
    required this.createdAt,
    this.logoUrl,
    this.businessId,
  });

  factory ClientLink.fromJson(Map<String, dynamic> json) => ClientLink(
        id: '${json['id']}',
        businessId: json['business_id'] as String?,
        businessName: '${json['business_name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
      );

  final String id;
  final String? businessId;
  final String businessName;
  final String? logoUrl;
  final DateTime createdAt;
}

class ClientOrder {
  const ClientOrder({
    required this.id,
    required this.orderNumber,
    required this.status,
    required this.businessName,
    required this.trackingToken,
    required this.createdAt,
    this.subject,
    this.knownTokens = const {},
  });

  factory ClientOrder.fromJson(Map<String, dynamic> json) => ClientOrder(
        id: '${json['id']}',
        orderNumber: json['order_number'] is num ? (json['order_number'] as num).toInt() : 0,
        status: '${json['status'] ?? ''}',
        subject: json['subject'] as String?,
        businessName: '${json['business_name'] ?? ''}',
        trackingToken: '${json['tracking_token']}',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        knownTokens: {for (final t in (json['known_tokens'] as List? ?? [])) '$t'},
      );

  final String id;
  final int orderNumber;
  final String status;
  final String? subject;
  final String businessName;
  final String trackingToken;
  final DateTime createdAt;

  /// Tous les jetons de suivi de l'ordre (dont expirés) : reconnaît un ordre déjà
  /// suivi sous un autre jeton
  final Set<String> knownTokens;

  String get reference => 'N° ${orderNumber.toString().padLeft(4, '0')}';

  String get label {
    final s = subject?.trim() ?? '';
    return s.isEmpty ? reference : '$reference · $s';
  }
}

class ClientOverview {
  const ClientOverview({
    required this.links,
    required this.orders,
    this.truncated = false,
    this.hasRecoveryCode,
    this.deviceCount,
  });

  factory ClientOverview.fromJson(Map<String, dynamic> json) {
    final profile = json['profile'] is Map ? Map<String, dynamic>.from(json['profile'] as Map) : const {};
    return ClientOverview._fromJson(
      json,
      // Absents avant la migration 199 : null = inconnu (rien n'est proposé)
      hasRecoveryCode: profile['has_recovery_code'] as bool?,
      deviceCount: profile['devices'] is num ? (profile['devices'] as num).toInt() : null,
    );
  }

  factory ClientOverview._fromJson(Map<String, dynamic> json, {bool? hasRecoveryCode, int? deviceCount}) =>
      ClientOverview(
        hasRecoveryCode: hasRecoveryCode,
        deviceCount: deviceCount,
        truncated: json['truncated'] == true,
        links: ((json['links'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => ClientLink.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        orders: ((json['orders'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => ClientOrder.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  final List<ClientLink> links;
  final List<ClientOrder> orders;

  /// Plus d'ordres que le plafond du serveur : [orders] n'est pas la liste complète
  final bool truncated;

  /// Le compte a un code de secours (null : serveur sans migration 199)
  final bool? hasRecoveryCode;

  /// Téléphones connectés au compte
  final int? deviceCount;
}

/// Code refusé par le serveur : message à afficher tel quel
class ClientCodeException implements Exception {
  const ClientCodeException(this.message, {this.code});

  final String message;

  /// Code d'erreur du serveur (`phone_in_use`, `under_watch`…), null si l'erreur
  /// vient de l'app
  final String? code;

  /// Numéro déjà vérifié sur un autre compte utilisé récemment (migration 201) :
  /// ce téléphone doit rejoindre ce compte au lieu d'en garder un second
  bool get phoneInUse => code == 'phone_in_use';

  @override
  String toString() => message;
}

