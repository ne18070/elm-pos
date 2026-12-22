import 'dart:async';
import 'dart:convert';

import 'package:app_badge_plus/app_badge_plus.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/my_order.dart';
import 'analytics.dart';
import 'crash_reporting.dart';
import 'firebase_setup.dart';

/// Notifications push (Firebase Cloud Messaging) des demandes suivies.
///
/// Le serveur (/api/client-push/notify) envoie une notification à chaque changement de
/// statut d'un ordre de service, aux téléphones enregistrés pour son jeton de suivi
/// (register_push_device, migration 159). Le toucher d'une notification ouvre le suivi.
/// Sans configuration Firebase (AppConfig.isPushConfigured), tout est désactivé sans erreur.
///
/// Jetons : getToken()/onTokenRefresh (jeton d'enregistrement FCM), adressé par
/// renderer/lib/fcm.ts via l'API HTTP v1 (`message.token`). firebase_messaging 17 les
/// marque obsolètes au profit de register()/onRegistered, qui renvoient un identifiant
/// d'installation pour un autre mode d'envoi (« direct send ») : à migrer avec le serveur.
// ignore_for_file: deprecated_member_use
class PushService {
  PushService(this._repository, this._store, this._messengerKey);

  /// Instance de l'app (créée dans main.dart)
  static late PushService instance;

  final BoutiqueRepository _repository;
  final LocalStore _store;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;

  bool _ready = false;
  String? _unavailableReason;
  /// Erreur technique de l'initialisation (écran Notifications, pour le support)
  String? _initError;
  String? _deviceToken;
  ValueChanged<Uri>? _openLink;
  Uri? _pendingLink;

  bool get isAvailable => _ready;

  final _foregroundLinks = StreamController<Uri>.broadcast();

  /// Lien des notifications reçues app ouverte : l'écran concerné se relit sans
  /// attendre un geste (« Nouvelle livraison » pendant que le livreur regarde sa liste)
  Stream<Uri> get foregroundLinks => _foregroundLinks.stream;

  /// Pourquoi les notifications sont indisponibles (null si elles marchent) : affiché
  /// à l'utilisateur plutôt qu'un échec silencieux — notamment une build compilée sans
  /// configuration Firebase valide.
  String? get unavailableReason => _ready ? null : _unavailableReason;

  String get _platform => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  Future<void> init() async {
    if (!AppConfig.isPushConfigured) {
      _unavailableReason = 'Notifications indisponibles dans cette version de l’app. '
          'Mettez l’app à jour.';
      debugPrint('Notifications désactivées : configuration Firebase absente ou invalide '
          '(FIREBASE_* non passés en --dart-define au build).');
      return;
    }
    try {
      // Déjà initialisé par CrashReporting au lancement (même appel, mémorisé)
      if (!await FirebaseSetup.ensure()) {
        throw StateError(FirebaseSetup.error ?? 'Firebase non initialisé');
      }
      final messaging = FirebaseMessaging.instance;
      await messaging.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);

      FirebaseMessaging.onMessage.listen((message) {
        if (message.data['kind'] == 'test') lastTestReceived.value = DateTime.now();
        final link = Uri.tryParse('${message.data['url'] ?? ''}');
        if (link != null && link.path.isNotEmpty) _foregroundLinks.add(link);
        // Ce téléphone vient d'être déconnecté de son compte (récupération sur un
        // autre téléphone) : l'avis s'affiche tout de suite, pas au prochain appel
        if (message.data['kind'] == 'signed_out') unawaited(ClientAccount.instance.checkConnection());
        // iOS affiche déjà la bannière système (setForegroundNotificationPresentationOptions
        // ci-dessus) : le bandeau de l'app la doublait. Android n'affiche rien app ouverte.
        if (defaultTargetPlatform != TargetPlatform.iOS) _showInApp(message);
        // App ouverte : la notification est vue, pas de pastille
        unawaited(clearBadge());
      });
      FirebaseMessaging.onMessageOpenedApp.listen(_openFromMessage);
      messaging.onTokenRefresh.listen((token) {
        _deviceToken = token;
        _registerAllTracked();
        ClientAccount.instance.updatePushToken(token, _platform);
      });
      final initial = await messaging.getInitialMessage();
      if (initial != null) _openFromMessage(initial);

      _ready = true;

      // Pastille de l'icône : effacée à chaque ouverture (lancement + retour au premier plan)
      unawaited(clearBadge());
      _lifecycle = AppLifecycleListener(onResume: () => unawaited(clearBadge()));

      // Permission déjà accordée : on réabonne les suivis (nouveau jeton, réinstallation…).
      // En arrière-plan : init() est attendu avant runApp, et getToken + un appel serveur
      // par suivi / rendez-vous / commande bloqueraient l'écran de démarrage sur un
      // réseau lent ou absent.
      unawaited(_refreshRegistrations(messaging));
    } catch (error, stack) {
      _unavailableReason = 'Notifications indisponibles sur ce téléphone pour le moment.';
      _initError = '$error';
      CrashReporting.record(error, stack, reason: 'Notifications indisponibles');
    }
  }

  Future<void> _refreshRegistrations(FirebaseMessaging messaging) async {
    try {
      final settings = await messaging.getNotificationSettings();
      if (!_isAuthorized(settings.authorizationStatus)) return;
      await _registerAllTracked();
      final token = _deviceToken;
      if (token != null) await ClientAccount.instance.updatePushToken(token, _platform);
    } catch (error) {
      debugPrint('Réabonnement des notifications impossible : $error');
    }
  }

  /// Gestionnaire d'ouverture des liens (/track/…) : défini par l'écran d'accueil.
  /// Un lien reçu avant (app lancée par une notification) est rejoué à ce moment.
  set onOpenLink(ValueChanged<Uri> handler) {
    _openLink = handler;
    final pending = _pendingLink;
    if (pending != null) {
      _pendingLink = null;
      handler(pending);
    }
  }

  /// Abonne ce téléphone aux notifications d'un suivi. La permission est demandée ici,
  /// au moment où elle a du sens (juste après une demande), pas au lancement de l'app.
  Future<bool> subscribe(String trackingToken) async {
    if (!_ready) return false;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_isAuthorized(settings.authorizationStatus)) return false;
      final token = await _token();
      if (token == null) return false;
      await _repository.registerPushDevice(trackingToken, token, _platform);
      return true;
    } catch (error) {
      debugPrint('Abonnement aux notifications impossible : $error');
      return false;
    }
  }

  /// Déjà prévenu pour ce suivi ? Sans rien demander : permission déjà accordée →
  /// (ré)abonnement, sans effet s'il l'était (un suivi gardé sur le téléphone est
  /// réabonné à chaque lancement). Faux si la permission manque ou hors ligne.
  Future<bool> subscribeIfAllowed(String trackingToken) async {
    if (!_ready) return false;
    try {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      if (!_isAuthorized(settings.authorizationStatus)) return false;
      final token = await _token();
      if (token == null) return false;
      await _repository.registerPushDevice(trackingToken, token, _platform);
      return true;
    } catch (error) {
      debugPrint('Abonnement aux notifications impossible : $error');
      return false;
    }
  }

  /// Abonne ce téléphone aux étapes d'une commande passée dans l'app (permission
  /// demandée ici, juste après la commande). RPC absente (migration 183 pas encore
  /// appliquée) ou hors ligne : sans conséquence, la commande reste dans « Mon espace ».
  Future<bool> subscribeOrder(String orderToken) async {
    if (!_ready) return false;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_isAuthorized(settings.authorizationStatus)) return false;
      final token = await _token();
      if (token == null) return false;
      await _repository.registerOrderPushDevice(orderToken, token, _platform);
      return true;
    } catch (error) {
      debugPrint('Abonnement aux notifications de la commande impossible : $error');
      return false;
    }
  }

  /// Abonne ce téléphone aux réponses de la boutique à une demande de rendez-vous.
  Future<bool> subscribeAppointment(String token) async {
    if (!_ready) return false;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_isAuthorized(settings.authorizationStatus)) return false;
      final fcm = await _token();
      if (fcm == null) return false;
      await _repository.registerAppointmentPushDevice(token, fcm, _platform);
      return true;
    } catch (error) {
      debugPrint('Abonnement aux notifications du rendez-vous impossible : $error');
      return false;
    }
  }

  /// Suivi retiré de « Mes suivis » : plus de notification pour lui sur ce téléphone.
  Future<void> unsubscribe(String trackingToken) async {
    if (!_ready) return;
    try {
      final token = await _token();
      if (token != null) await _repository.unregisterPushDevice(trackingToken, token);
    } catch (error) {
      debugPrint('Désabonnement impossible : $error');
    }
  }

  /// Jeton de cet appareil pour le compte client (permission demandée ici, à la
  /// création du compte). Null si refusé ou notifications non configurées.
  Future<String?> deviceToken() async {
    if (!_ready) return null;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_isAuthorized(settings.authorizationStatus)) return null;
      return await _token();
    } catch (error) {
      debugPrint('Jeton de notification indisponible : $error');
      return null;
    }
  }

  String get platform => _platform;

  Future<String?>? _tokenRequest;

  /// Attente du jeton APNs sur iOS (il arrive peu après l'acceptation de la permission)
  static const _apnsRetries = 5;
  static const _apnsDelay = Duration(seconds: 1);

  /// Jeton FCM de ce téléphone. Sur iOS, Firebase ne le donne qu'une fois reçu le jeton
  /// APNs d'Apple, qui arrive peu APRÈS l'acceptation de la permission : appelé tout de
  /// suite, getToken() échouait (apns-token-not-set) et la première commande ou le
  /// premier suivi n'était pas abonné. Null : toujours pas de jeton APNs (rattrapé par
  /// onTokenRefresh et au lancement suivant). Appels simultanés : une seule attente.
  Future<String?> _token() async {
    final cached = _deviceToken;
    if (cached != null) return cached;
    return _tokenRequest ??= _fetchToken().whenComplete(() => _tokenRequest = null);
  }

  Future<String?> _fetchToken() async {
    final messaging = FirebaseMessaging.instance;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      var apns = await messaging.getAPNSToken();
      for (var i = 0; apns == null && i < _apnsRetries; i++) {
        await Future<void>.delayed(_apnsDelay);
        apns = await messaging.getAPNSToken();
      }
      if (apns == null) return null;
    }
    final token = await messaging.getToken();
    if (token != null) _deviceToken = token;
    return token;
  }

  /// Jeton FCM déjà obtenu sur ce téléphone, sans demander la permission
  /// (désinscription de l'espace partenaire à la déconnexion)
  String? get cachedToken => _deviceToken;

  // ignore: unused_field — gardé en vie pour recevoir les retours au premier plan
  AppLifecycleListener? _lifecycle;

  /// Efface le nombre sur l'icône de l'app, sur le téléphone et côté serveur (sinon
  /// la prochaine notification repartirait de l'ancien compte). Sans permission de
  /// notification, pas de jeton : rien à effacer côté serveur.
  Future<void> clearBadge() async {
    if (!_ready) return;
    try {
      await AppBadgePlus.updateBadge(0);
    } catch (error) {
      debugPrint('Pastille non effacée : $error');
    }
    try {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      if (!_isAuthorized(settings.authorizationStatus)) return;
      final token = await _token();
      if (token != null) await _repository.clearPushBadge(token);
    } catch (error) {
      debugPrint('Compteur de notifications non remis à zéro : $error');
    }
  }

  /// Réabonne ce téléphone à tout « Mon espace » (éléments récupérés du compte
  /// client), sans demander la permission : rien si elle n'est pas accordée.
  Future<void> refreshSubscriptions() async {
    if (!_ready) return;
    try {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      if (!_isAuthorized(settings.authorizationStatus)) return;
      await _registerAllTracked();
    } catch (error) {
      debugPrint('Réabonnement des notifications impossible : $error');
    }
  }

  Future<void> _registerAllTracked() async {
    final token = await _token();
    if (token == null) return;
    // Les ordres synchronisés (boutique liée) ne sont pas abonnés : le serveur les
    // notifie via la liaison et revérifie le numéro de l'ordre à chaque envoi. Un
    // abonnement au jeton survivrait à une correction de ce numéro.
    for (final request in await _store.trackedRequests()) {
      if (request.fromAccount) continue;
      try {
        await _repository.registerPushDevice(request.token, token, _platform);
      } catch (_) {
        // Lien expiré : rien à faire, le suivi reste consultable s'il est encore valide
      }
    }
    for (final appointment in await _store.myAppointments()) {
      if (!appointment.isOpen) continue;
      try {
        await _repository.registerAppointmentPushDevice(appointment.token, token, _platform);
      } catch (_) {
        // Migration 185 absente ou rendez-vous disparu
      }
    }
    // Commandes passées dans l'app encore en cours : même chose (nouveau jeton FCM)
    for (final order in await _store.myOrders()) {
      final orderToken = order.token;
      if (orderToken == null || !(order.isOpen || order.stage == MyOrderStage.unknown)) continue;
      try {
        await _repository.registerOrderPushDevice(orderToken, token, _platform);
      } catch (_) {
        // Migration 183 absente ou commande disparue : rien à faire
      }
    }
  }

  // ── Écran Notifications : diagnostic + test ───────────────────────────────

  /// Heure de réception d'une notification de test, app ouverte
  final lastTestReceived = ValueNotifier<DateTime?>(null);

  /// État des notifications sur ce téléphone, étape par étape, sans rien demander
  Future<PushDiagnosis> diagnose() async {
    if (!_ready) {
      return PushDiagnosis(
        configured: AppConfig.isPushConfigured,
        initialized: false,
        error: _initError,
      );
    }
    AuthorizationStatus? status;
    String? token;
    String? error;
    try {
      status = (await FirebaseMessaging.instance.getNotificationSettings()).authorizationStatus;
    } catch (e) {
      error = '$e';
    }
    try {
      token = await _token();
      // Permission accordée mais rien d'Apple : capability Push absente du build
      // (IOS_PUSH_ENABLED) ou réseau Apple injoignable
      if (token == null && defaultTargetPlatform == TargetPlatform.iOS && status != null && _isAuthorized(status)) {
        error ??= 'Jeton Apple (APNs) non reçu';
      }
    } catch (e) {
      error ??= '$e';
    }
    return PushDiagnosis(
      configured: true,
      initialized: true,
      permission: status,
      hasToken: token != null && token.isNotEmpty,
      error: error,
    );
  }

  /// Demande la permission (écran Notifications). Accordée : réabonne tout de suite
  /// les suivis, commandes et rendez-vous de ce téléphone, et le compte client.
  Future<bool> requestPermission() async {
    if (!_ready) return false;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_isAuthorized(settings.authorizationStatus)) return false;
      await _token();
      await _refreshRegistrations(FirebaseMessaging.instance);
      return true;
    } catch (error) {
      debugPrint('Permission de notification : $error');
      return false;
    }
  }

  /// Fait envoyer une notification de test à ce téléphone par le serveur, après
  /// [delaySeconds] (le temps de quitter l'app). Renvoie le résultat du serveur :
  /// sent, unregistered, not_configured, too_soon, error, ou offline.
  Future<String> sendTest({int delaySeconds = 0}) async {
    final token = _deviceToken;
    if (!_ready || token == null) return 'no_token';
    try {
      final res = await http
          .post(
            Uri.parse('${AppConfig.siteUrl}/api/client-push/test'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'token': token, 'delay': delaySeconds}),
          )
          .timeout(const Duration(seconds: 20));
      final body = jsonDecode(res.body);
      return body is Map && body['result'] is String ? body['result'] as String : 'error';
    } catch (error) {
      debugPrint('Test de notification impossible : $error');
      return 'offline';
    }
  }

  bool _isAuthorized(AuthorizationStatus status) =>
      status == AuthorizationStatus.authorized || status == AuthorizationStatus.provisional;

  /// iOS peut signaler le même toucher deux fois (getInitialMessage + onMessageOpenedApp)
  final _openedMessages = <String>{};

  void _openFromMessage(RemoteMessage message) {
    final id = message.messageId;
    if (id != null && !_openedMessages.add(id)) return;
    final uri = Uri.tryParse('${message.data['url'] ?? ''}');
    if (uri == null || uri.path.isEmpty) return;
    Analytics.pushOpened(uri, kind: message.data['kind']?.toString());
    final handler = _openLink;
    if (handler == null) {
      _pendingLink = uri;
    } else {
      handler(uri);
    }
  }

  /// App ouverte : Android n'affiche pas la notification système, on la montre dans l'app.
  void _showInApp(RemoteMessage message) {
    final notification = message.notification;
    if (notification == null) return;
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(
            [notification.title, notification.body].whereType<String>().join('\n'),
          ),
          action: SnackBarAction(label: 'Voir', onPressed: () => _openFromMessage(message)),
        ),
      );
  }
}

/// Résultat du diagnostic de l'écran Notifications
class PushDiagnosis {
  const PushDiagnosis({
    required this.configured,
    required this.initialized,
    this.permission,
    this.hasToken = false,
    this.error,
  });

  /// Version de l'app compilée avec la configuration Firebase
  final bool configured;

  /// Firebase démarré sur ce téléphone
  final bool initialized;

  /// null : inconnue (Firebase non démarré)
  final AuthorizationStatus? permission;

  /// Jeton FCM obtenu : le téléphone est joignable par Google
  final bool hasToken;

  /// Erreur technique brute (SERVICE_NOT_AVAILABLE…), montrée pour le support
  final String? error;

  bool get permitted =>
      permission == AuthorizationStatus.authorized || permission == AuthorizationStatus.provisional;

  bool get permissionDenied => permission == AuthorizationStatus.denied;

  /// Pas de services Google Play (ex. Huawei récents) ou services bloqués
  bool get playServicesMissing {
    final e = error ?? '';
    return e.contains('SERVICE_NOT_AVAILABLE') ||
        e.contains('MISSING_INSTANCEID_SERVICE') ||
        e.contains('Google Play') ||
        e.contains('GooglePlayServices');
  }

  bool get ok => configured && initialized && permitted && hasToken;
}
