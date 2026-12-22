import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../data/secure_values.dart';
import '../services/analytics.dart';
import '../services/crash_reporting.dart';
import '../services/push_service.dart';
import 'business_header_client.dart';

/// Session de l'espace partenaire, sur un client Supabase DISTINCT de la vitrine.
///
/// La lecture publique des boutiques (products_public_read, categories_public_read…)
/// est réservée au rôle `anon` : si l'acheteur partageait le client du partenaire
/// connecté, il ne verrait plus que les produits de sa propre boutique. La vitrine
/// reste donc anonyme ; seul ce client porte le jeton du partenaire.
/// Une boutique ne commande pas chez elle-même (même texte que le serveur, migration 240)
const ownShopMessage = 'Vous faites partie de l’équipe de cette boutique : vous ne pouvez pas y commander '
    'comme client. Pour une vente, utilisez la caisse.';

/// Message du serveur sans son code PROPRE_BOUTIQUE (migration 240)
String withoutOwnShopCode(String raw) {
  const code = 'PROPRE_BOUTIQUE:';
  return raw.startsWith(code) ? raw.substring(code.length).trim() : raw;
}

class PartnerSession extends ChangeNotifier {
  PartnerSession._(this.client);

  static PartnerSession? _instance;

  /// Créée à la première ouverture de l'espace partenaire, puis réutilisée.
  static PartnerSession get instance => _instance ??= PartnerSession._(
        SupabaseClient(
          AppConfig.supabaseUrl,
          AppConfig.supabaseAnonKey,
          authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
          // En-tête x-business-id : la RLS suit la boutique affichée ici (migration 189)
          httpClient: BusinessHeaderClient.instance,
        ),
      );

  static const _storageKey = 'partner_session_v1';

  final SupabaseClient client;
  StreamSubscription<AuthState>? _subscription;
  bool _restored = false;

  User? get user => client.auth.currentUser;
  bool get isSignedIn => client.auth.currentSession != null;

  /// Un compte partenaire est connecté sur ce téléphone (session ouverte ou
  /// enregistrée), sans créer le client Supabase. Espace partenaire et compte
  /// client s'excluent : un téléphone est soit celui d'une boutique, soit celui
  /// d'un client.
  static Future<bool> hasSavedSession() async {
    if (_instance?.isSignedIn ?? false) return true;
    return _savedSessionExists();
  }

  /// Session enregistrée (trousseau / Keystore, jamais dans les sauvegardes). Illisible
  /// pour le moment : supposée présente, comme une session qu'on n'a pas pu rafraîchir.
  static Future<bool> _savedSessionExists() async {
    try {
      return await SecureValues.read(_storageKey) != null;
    } on SecureValueUnavailable {
      return true;
    }
  }

  /// L'espace partenaire connecté empêche-t-il le compte client ? Pas pour un compte
  /// seulement livreur : un livreur est aussi un client (exception à la règle « un
  /// téléphone = une boutique ou un client »). Compte connecté par numéro (sans
  /// email, migration 233) : toujours un livreur.
  static Future<bool> blocksClientAccount() async {
    if (!await hasSavedSession()) return false;
    final user = _instance?.client.auth.currentUser;
    if (user != null && (user.email ?? '').isEmpty && (user.phone ?? '').isNotEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    return !(prefs.getBool(_livreurOnlyKey) ?? false);
  }

  /// Connexion livreur ouverte depuis un téléphone qui a un compte client : à la
  /// première lecture des rôles, un compte qui gère une boutique (ou n'en a aucune,
  /// sans être livreur) est déconnecté. [livreurRefusal] : le message à afficher.
  static bool livreurCheckPending = false;
  static String? livreurRefusal;

  static const _livreurOnlyKey = 'partner_livreur_only';
  static const _teamHomeKey = 'partner_team_home';
  static const _teamBusinessesKey = 'partner_team_businesses';

  /// Boutiques dont le compte connecté fait partie de l'équipe (tout rôle sauf
  /// livreur), relues à chaque ouverture de l'espace partenaire. Une boutique ne
  /// commande pas chez elle-même ; un livreur, si (il est aussi un client).
  static Future<void> setTeamBusinesses(Iterable<String> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_teamBusinessesKey, ids.toList());
  }

  /// Le compte partenaire de ce téléphone fait-il partie de l'équipe de [businessId] ?
  static Future<bool> isTeamMemberOf(String businessId) async {
    if (!await hasSavedSession()) return false;
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_teamBusinessesKey) ?? const []).contains(businessId);
  }

  /// Compte seulement livreur connecté sur ce téléphone : l'app s'ouvre sur « Mes
  /// livraisons » à la place de l'annuaire (HomeScreen). Lu au démarrage, avant le premier écran.
  static final livreurOnly = ValueNotifier<bool>(false);

  /// Compte de l'équipe d'une boutique (propriétaire, gérant, accès gestion) connecté
  /// sur ce téléphone : l'app s'ouvre sur l'espace partenaire à la place de l'annuaire.
  /// Lu au démarrage seulement (setTeamHome n'écrit que pour le prochain lancement).
  static final teamHome = ValueNotifier<bool>(false);

  /// L'espace partenaire est l'accueil de l'app (livreur ou équipe d'une boutique)
  static bool get partnerHome => livreurOnly.value || teamHome.value;

  /// Parti voir l'annuaire depuis l'espace partenaire servant d'accueil : l'annuaire
  /// le remplace jusqu'au retour (bouton, retour arrière, alerte). En mémoire
  /// seulement : l'app rouvre toujours sur l'espace partenaire.
  static final partnerBrowsing = ValueNotifier<bool>(false);

  static Future<void> loadLivreurOnly() async {
    final signedIn = await _savedSessionExists();
    final prefs = await SharedPreferences.getInstance();
    livreurOnly.value = (prefs.getBool(_livreurOnlyKey) ?? false) && signedIn;
    teamHome.value = !livreurOnly.value && (prefs.getBool(_teamHomeKey) ?? false) && signedIn;
  }

  /// Équipe d'une boutique : l'espace partenaire devient l'accueil au PROCHAIN
  /// lancement (jamais en cours d'utilisation : l'écran ouvert ne se ferme pas sous
  /// les doigts, à la première connexion comme à la création de la boutique)
  static Future<void> setTeamHome(bool value) async {
    if (value) Analytics.setSpace(AnalyticsSpace.partenaire);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_teamHomeKey, value);
  }

  /// Rôles du compte relus. Devenu gérant : compte au prochain lancement seulement, pour
  /// ne pas fermer l'espace en cours d'utilisation.
  static Future<void> setLivreurOnly(bool value) async {
    if (value) {
      livreurOnly.value = true;
      Analytics.setSpace(AnalyticsSpace.livreur);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_livreurOnlyKey, value);
  }

  /// Plus de session : l'annuaire redevient l'accueil
  static Future<void> _forget(SharedPreferences prefs) async {
    await SecureValues.delete(_storageKey);
    await prefs.remove(_livreurOnlyKey);
    await prefs.remove(_teamHomeKey);
    await prefs.remove(_teamBusinessesKey);
    livreurOnly.value = false;
    teamHome.value = false;
    partnerBrowsing.value = false;
    Analytics.setSpace(AnalyticsSpace.client);
  }

  Future<void>? _restoring;

  /// Session enregistrée mais pas encore restaurée (échec réseau au
  /// rafraîchissement du jeton) : le compte partenaire est toujours là, seule la
  /// connexion manque. À distinguer d'une session absente ou révoquée.
  bool get restorePending => !_restored && !isSignedIn;

  /// Restaure la session enregistrée (rafraîchit le jeton s'il a expiré).
  /// Appelée à chaque ouverture de l'espace partenaire : après un échec réseau, la
  /// session reste enregistrée et la restauration est retentée à l'ouverture suivante.
  Future<void> restore() {
    _subscription ??= client.auth.onAuthStateChange.listen(_persist, onError: _onAuthError);
    if (_restored || isSignedIn) return Future.value();
    return _restoring ??= _restore().whenComplete(() => _restoring = null);
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final String? saved;
    try {
      saved = await SecureValues.read(_storageKey);
    } on SecureValueUnavailable {
      // Trousseau / Keystore indisponible : comme un échec réseau, la session reste
      // enregistrée et la restauration est retentée à la prochaine ouverture
      notifyListeners();
      return;
    }
    if (saved == null) {
      _restored = true;
      return;
    }
    try {
      await client.auth.recoverSession(saved);
      _restored = true;
    } on AuthRetryableFetchException {
      // Hors ligne ou réseau instable pendant le rafraîchissement du jeton : la
      // session reste enregistrée (_restored reste faux : nouvel essai à la
      // prochaine ouverture). L'effacer obligeait à se reconnecter après chaque
      // ouverture sans réseau.
    } on AuthException {
      // Jeton révoqué ou expiré depuis trop longtemps : nouvelle connexion
      await _forget(prefs);
      _restored = true;
    } on FormatException {
      // Session enregistrée illisible
      await _forget(prefs);
      _restored = true;
    } catch (_) {
      // Autre échec réseau (socket, DNS…) : même chose qu'AuthRetryableFetchException
    }
    notifyListeners();
  }

  /// Supabase émet aussi sur ce flux les échecs de rafraîchissement du jeton, y compris
  /// ceux du rafraîchissement automatique en arrière-plan. Hors ligne, c'est attendu :
  /// la session est conservée et Supabase réessaie tout seul. Sans ce gestionnaire,
  /// l'erreur n'était attrapée nulle part et remontait comme un plantage.
  void _onAuthError(Object error, StackTrace stack) {
    if (error is AuthException) {
      debugPrint('Session partenaire non rafraîchie : $error');
      return;
    }
    CrashReporting.record(error, stack, reason: 'Session partenaire');
  }

  Future<void> _persist(AuthState state) async {
    final prefs = await SharedPreferences.getInstance();
    final session = state.session;
    // Seule une déconnexion efface la session enregistrée : un événement sans
    // session (état initial, rafraîchissement raté hors ligne) ne doit pas la perdre.
    if (state.event == AuthChangeEvent.signedOut) {
      await _forget(prefs);
    } else if (session != null) {
      await SecureValues.write(_storageKey, jsonEncode(session.toJson()));
    }
    notifyListeners();
  }

  /// Mêmes identifiants que sur elm-app.click (email + mot de passe).
  Future<void> signIn(String email, String password) async {
    await client.auth.signInWithPassword(email: email.trim().toLowerCase(), password: password);
  }

  // ── Livreur : connexion par numéro + code SMS (migration 233) ───────────────
  // Pas d'email : le numéro EST le compte. Le code prouve le numéro, et la session
  // ouverte est celle de l'espace partenaire (gardée comme une connexion par email).

  /// Envoie le code au numéro [e164] (+221…), par SMS ou par WhatsApp
  Future<void> sendLivreurCode(String e164, {bool whatsapp = false}) async {
    await client.auth.signInWithOtp(
      phone: e164,
      channel: whatsapp ? OtpChannel.whatsapp : OtpChannel.sms,
    );
  }

  /// Ouvre la session avec le code reçu. Ensuite : [livreurSignIn].
  Future<void> verifyLivreurCode(String e164, String code) async {
    await client.auth.verifyOTP(phone: e164, token: code.trim(), type: OtpType.sms);
  }

  /// Crée le profil livreur au premier passage ([name] obligatoire : sinon
  /// [LivreurNameRequired]) et rattache les commandes où un client l'a invité.
  /// Renvoie le nombre de commandes rattachées.
  Future<int> livreurSignIn({String? name}) async {
    try {
      final data = await client.rpc('livreur_phone_sign_in', params: {'p_name': name});
      return ((data as Map?)?['attached'] as num?)?.toInt() ?? 0;
    } on PostgrestException catch (e) {
      if (e.message.contains('NOM_REQUIS')) throw const LivreurNameRequired();
      rethrow;
    }
  }

  /// Email déjà utilisé par un compte ELM (même contrôle que /signup sur le web).
  Future<bool> emailExists(String email) async {
    final result = await client.rpc('check_email_exists', params: {'p_email': email.trim().toLowerCase()});
    return result == true;
  }

  /// Crée le compte. Renvoie false si Supabase exige d'abord la confirmation de l'email
  /// (pas de session tant que le lien reçu n'a pas été ouvert).
  /// L'établissement à créer est gardé dans le compte (métadonnées) et pas seulement
  /// sur ce téléphone : avec confirmation d'email, la première connexion peut se faire
  /// sur le web ou un autre appareil, qui le créent alors à leur tour.
  Future<bool> signUp(String email, String password, {required String businessName, required String sector}) async {
    final normalized = email.trim().toLowerCase();
    final response = await client.auth.signUp(
      email: normalized,
      password: password,
      emailRedirectTo: '${AppConfig.siteUrl}/login',
      data: {
        'full_name': normalized.split('@').first,
        'business_name': businessName,
        'business_sector': sector,
        'signup_source': 'app',
      },
    );
    return response.session != null;
  }

  /// Lien de réinitialisation envoyé par email, ouvert sur le site (page /reset-password).
  Future<void> sendPasswordReset(String email) async {
    await client.auth.resetPasswordForEmail(
      email.trim().toLowerCase(),
      redirectTo: '${AppConfig.siteUrl}/reset-password',
    );
  }

  /// Déconnexion de ce téléphone seulement (le web et la caisse restent connectés).
  Future<void> signOut() async {
    // Tant que la session est valide : ce téléphone ne reçoit plus les alertes du compte
    final fcmToken = PushService.instance.cachedToken;
    if (fcmToken != null && client.auth.currentSession != null) {
      try {
        await client.rpc('unregister_partner_push_device', params: {'p_fcm_token': fcmToken});
      } catch (_) {
        // Migration 186 absente ou hors ligne : le serveur nettoiera au premier envoi raté
      }
    }
    try {
      await client.auth.signOut(scope: SignOutScope.local);
    } finally {
      BusinessHeaderClient.instance.businessId = null;
      final prefs = await SharedPreferences.getInstance();
      await _forget(prefs);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}

/// Premier passage d'un livreur connecté par son numéro : son nom est demandé
class LivreurNameRequired implements Exception {
  const LivreurNameRequired();
}
