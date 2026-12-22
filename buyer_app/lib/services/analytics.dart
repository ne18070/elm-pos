import 'dart:async';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../config.dart';
import 'firebase_setup.dart';

/// Mesure d'usage (Google Analytics pour Firebase) : combien de téléphones ouvrent
/// l'app chaque jour (first_open, session_start et user_engagement sont automatiques),
/// quels écrans servent, et ce qu'on y fait (commande envoyée, produit partagé,
/// résumé du matin ouvert…).
///
/// AUCUNE donnée personnelle : jamais de nom, de téléphone, d'adresse ni d'identifiant
/// (compte, boutique, commande, produit) — chaque paramètre vient d'une liste FERMÉE
/// (les enums ci-dessous), jamais d'un texte saisi ou lu du serveur. Pas de setUserId,
/// pas d'identifiant publicitaire (retiré par tool/configure_platforms.py), aucun
/// consentement publicitaire. Désactivé en mode debug et sans configuration Firebase.
class Analytics {
  static FirebaseAnalytics? _instance;

  /// Tests : reçoit chaque événement au lieu de Firebase
  @visibleForTesting
  static void Function(String name, Map<String, Object> parameters)? debugSink;

  static String? _lastScreen;

  static Future<void> init() async {
    if (!await FirebaseSetup.ensure()) return;
    try {
      final analytics = FirebaseAnalytics.instance;
      // Debug : rien n'est envoyé, même avec la configuration Firebase
      await analytics.setAnalyticsCollectionEnabled(!kDebugMode);
      if (kDebugMode) return;
      // Mêmes valeurs que les réglages natifs (configure_platforms.py), au cas où
      // une version du SDK les ignorerait : mesure seulement, rien pour la publicité
      await analytics.setConsent(
        analyticsStorageConsentGranted: true,
        adStorageConsentGranted: false,
        adUserDataConsentGranted: false,
        adPersonalizationSignalsConsentGranted: false,
      );
      await analytics.setUserProperty(name: 'distribution', value: AppConfig.distribution);
      _instance = analytics;
    } catch (e) {
      debugPrint('Mesure d’usage indisponible : $e');
    }
  }

  static bool get _active => _instance != null || debugSink != null;

  static void _log(String name, [Map<String, Object> parameters = const {}]) {
    assert(isValidName(name), 'Nom d’événement invalide : $name');
    final sink = debugSink;
    if (sink != null) {
      sink(name, parameters);
      return;
    }
    final analytics = _instance;
    if (analytics == null) return;
    unawaited(analytics
        .logEvent(name: name, parameters: parameters.isEmpty ? null : parameters)
        .catchError((Object e) => debugPrint('Événement $name non envoyé : $e')));
  }

  static void _property(String name, String value) {
    final sink = debugSink;
    if (sink != null) {
      sink('user_property', {name: value});
      return;
    }
    final analytics = _instance;
    if (analytics == null) return;
    unawaited(analytics
        .setUserProperty(name: name, value: value)
        .catchError((Object e) => debugPrint('Propriété $name non envoyée : $e')));
  }

  /// Écran affiché. Le même écran deux fois de suite ne compte qu'une fois : les
  /// onglets le signalent à chaque reconstruction.
  static void screen(AnalyticsScreen screen) {
    if (!_active || _lastScreen == screen.report) return;
    _lastScreen = screen.report;
    final sink = debugSink;
    if (sink != null) {
      sink('screen_view', {'screen_name': screen.report});
      return;
    }
    unawaited(_instance!
        .logScreenView(screenName: screen.report, screenClass: screen.report)
        .catchError((Object e) => debugPrint('Écran ${screen.report} non envoyé : $e')));
  }

  /// À appeler dans build : compte l'écran seulement quand il est au premier plan
  /// (pas sous un autre écran qui le reconstruit), et de nouveau quand on y revient
  static void screenOf(BuildContext context, AnalyticsScreen screen) {
    if (!_active) return;
    if (ModalRoute.isCurrentOf(context) ?? true) Analytics.screen(screen);
  }

  /// Espace utilisé sur ce téléphone (propriété de l'utilisateur) : sépare les
  /// usages acheteur, commerçant et livreur dans les rapports
  static void setSpace(AnalyticsSpace space) => _property('espace', space.name);

  /// Activité de la boutique ouverte dans l'espace partenaire
  static void setActivity({required bool products, required bool services}) =>
      _property('activite', products && services ? 'mixte' : (services ? 'services' : 'produits'));

  // ── Acheteur ─────────────────────────────────────────────────────────────

  /// Vitrine d'une boutique (produits) ou page de services ouverte
  static void shopOpened({required bool services}) =>
      _log('shop_open', {'kind': services ? 'services' : 'boutique'});

  static void addToCart() => _log('add_to_cart');

  static void beginCheckout() => _log('begin_checkout');

  /// Commande envoyée. Un renvoi après coupure (même commande) ne compte pas.
  static void orderSent({required bool delivery, required bool ownLivreur}) => _log('order_sent', {
        'delivery': delivery ? (ownLivreur ? 'own_livreur' : 'delivery') : 'pickup',
      });

  static void serviceRequestSent() => _log('service_request_sent');

  static void appointmentRequested() => _log('appointment_requested');

  static void reviewSent({required bool service}) =>
      _log('review_sent', {'kind': service ? 'service' : 'order'});

  // ── Partage (acheteur et partenaire) ─────────────────────────────────────

  /// Produit ou prestation partagé (statut WhatsApp, message…) — seulement quand la
  /// feuille de partage n'a pas été fermée sans rien choisir
  static void offerShared({required bool service, required ShareSource source}) =>
      _log('offer_share', {'kind': service ? 'service' : 'product', 'source': source.report});

  /// « Un autre » sur la carte « À la une »
  static void dailyPickSkipped() => _log('daily_pick_skip');

  // ── Espace partenaire ────────────────────────────────────────────────────

  /// Action de travail faite dans l'app : c'est ce qui dit si une boutique s'en sert
  static void partnerAction(PartnerAction action) => _log('partner_action', {'action': action.report});

  /// « Inviter mes clients » : invitation WhatsApp ou partage groupé
  static void clientsInvited({required bool several}) =>
      _log('clients_invite', {'method': several ? 'share_sheet' : 'whatsapp'});

  /// Boutique créée depuis l'app (« Créer ma boutique »)
  static void businessCreated({required bool services}) =>
      _log('business_created', {'sector': services ? 'services' : 'boutique'});

  static void morningSummaryToggled(bool enabled) =>
      _log('morning_summary_toggle', {'enabled': enabled ? 'on' : 'off'});

  // ── Notifications ────────────────────────────────────────────────────────

  /// Notification touchée. « notification_open » est un nom réservé de Firebase.
  static void pushOpened(Uri url, {String? kind}) => _log('push_open', {'category': pushCategory(url, kind: kind)});

  /// Catégorie d'une notification d'après son type ou son lien — jamais le lien
  /// lui-même (il contient le jeton de suivi, l'identifiant de la commande…)
  static String pushCategory(Uri url, {String? kind}) {
    if (kind != null && knownPushKinds.contains(kind)) return kind;
    final path = url.path;
    if (url.queryParameters['a_la_une'] == '1') return 'a_la_une';
    if (path.startsWith('/partenaire/')) {
      return switch (path.split('/').where((s) => s.isNotEmpty).elementAtOrNull(1)) {
        'commandes' => 'shop_order',
        'rendez-vous' => 'shop_appointment',
        'atelier' => 'shop_workshop',
        'livraisons' => 'livreur',
        _ => 'partner',
      };
    }
    if (path.startsWith('/mon-espace/services')) return 'client_service';
    if (path.startsWith('/mon-espace')) return 'client_order';
    if (path.startsWith('/track/')) return 'client_tracking';
    if (path.startsWith('/mon-compte')) return 'client_account';
    if (path.startsWith('/boutique/') || path.startsWith('/services/')) return 'shop_link';
    return 'other';
  }

  /// Types envoyés dans `data.kind` par le serveur (renderer/lib/fcm.ts)
  static const knownPushKinds = {
    'morning_summary', 'broadcast', 'test', 'signed_out', 'phone_reassigned', 'account_recovery',
  };

  /// Règles de Google Analytics : 40 caractères au plus, lettre d'abord, pas de
  /// préfixe réservé
  @visibleForTesting
  static bool isValidName(String name) =>
      RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,39}$').hasMatch(name) &&
      !name.startsWith('firebase_') &&
      !name.startsWith('google_') &&
      !name.startsWith('ga_');

  @visibleForTesting
  static void resetForTest() {
    _lastScreen = null;
    debugSink = null;
  }
}

/// Espace principal du téléphone (propriété « espace »)
enum AnalyticsSpace { client, partenaire, livreur, gestion }

/// Écrans mesurés. [report] est le nom vu dans les rapports : ne jamais le changer
/// (l'historique serait coupé en deux).
enum AnalyticsScreen {
  // Acheteur
  directory('annuaire'),
  shop('boutique'),
  services('services'),
  cart('panier'),
  checkout('commande'),
  mySpace('mon_espace'),
  tracking('suivi'),
  clientAccount('compte_client'),
  notifications('notifications'),
  // Espace partenaire
  partnerOrders('partenaire_commandes'),
  partnerWorkshop('partenaire_atelier'),
  partnerProducts('partenaire_produits'),
  partnerServices('partenaire_prestations'),
  partnerShop('partenaire_ma_boutique'),
  partnerInvite('partenaire_inviter'),
  partnerReviews('partenaire_avis'),
  gestionDashboard('gestion_tableau_de_bord'),
  gestionExpenses('gestion_depenses'),
  livreurDeliveries('livreur_livraisons');

  const AnalyticsScreen(this.report);
  final String report;
}

/// D'où vient un partage
enum ShareSource {
  /// Carte « À la une » de l'espace partenaire
  dailyPick('a_la_une'),

  /// Liste Produits / Prestations de l'espace partenaire
  partnerList('partner_list'),

  /// Fiche d'édition du produit / de la prestation
  partnerForm('partner_form'),

  /// Fiche produit / prestation de la vitrine (client, ou version 1.3.0 ouverte
  /// par le résumé du matin)
  storefront('vitrine');

  const ShareSource(this.report);
  final String report;
}

/// Actions de travail mesurées dans l'espace partenaire
enum PartnerAction {
  orderPaid('order_paid'),
  orderHandover('order_handover'),
  orderCancelled('order_cancelled'),
  orderPreparing('order_preparing'),
  livreurAssigned('livreur_assigned'),
  deliveryStarted('delivery_started'),
  orderClaimed('order_claimed'),
  appointmentAnswered('appointment_answered'),
  workStatus('work_status'),
  productSaved('product_saved'),
  serviceSaved('service_saved'),
  reviewReplied('review_replied'),
  expenseRecorded('expense_recorded');

  const PartnerAction(this.report);
  final String report;
}
