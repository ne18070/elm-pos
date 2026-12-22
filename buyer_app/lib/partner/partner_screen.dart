import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../data/client_account.dart';
import '../screens/notifications_screen.dart';
import '../services/analytics.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/busy_dialog.dart';
import '../widgets/common.dart';
import '../widgets/contact_sheet.dart';
import 'account_deletion_screen.dart';
import 'dashboard_screen.dart';
import 'expenses_screen.dart';
import 'gestion_home.dart';
import 'invite_clients_screen.dart';
import 'livreur_cash.dart';
import 'livreur_home.dart';
import 'livreur_phone_login_screen.dart';
import 'orders_tab.dart';
import 'daily_pick.dart';
import 'partner_alert_cleanup.dart';
import 'partner_drawer.dart';
import 'partner_login_screen.dart';
import 'partner_nav.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_reviews_screen.dart';
import 'partner_session.dart';
import 'partner_widgets.dart' show showPartnerToast;
import 'partner_signup_screen.dart'
    show
        BusinessKind,
        BusinessKindPicker,
        clearPendingBusiness,
        pendingBusinessKindKey,
        pendingBusinessNameKey,
        pendingBusinessRequestId;
import 'product_form_screen.dart';
import 'product_share_action.dart';
import 'appointments_tab.dart';
import 'service_catalog_tab.dart';
import 'shop_settings_screen.dart';
import '../services/crash_reporting.dart';

/// Onglet ouvert par une alerte push de la boutique (/api/client-push/shop-alert)
/// Migration 260 (résumé du matin) : [dailyPick] carte « À la une », [offers] produits /
/// prestations, [shop] « Ma boutique », [invite] « Inviter mes contacts ».
enum PartnerAlertTarget { appointments, orders, workshop, deliveries, dailyPick, offers, shop, invite }

/// Alerte push touchée : lien `/partenaire/<cible>?business=<id>[&commande=<id>]`
class PartnerAlert {
  const PartnerAlert({required this.businessId, required this.target, this.orderId});

  final String? businessId;
  final PartnerAlertTarget target;

  /// Commande en ligne à ouvrir directement (nouvelle commande)
  final String? orderId;

  /// null : ce n'est pas un lien de l'espace partenaire.
  ///
  /// Résumé du matin (migration 260), liens que la version 1.3.0 comprend aussi :
  /// - « À la une » = lien direct de l'élément + `a_la_une=1`
  ///   (`/boutique/<id boutique>?produit=<id>&a_la_une=1`) : 1.3.0 ouvre la fiche publique
  ///   (bouton « Partager ») ; ici, la carte « À la une » de l'espace partenaire ;
  /// - conseils = `/partenaire/livraisons?business=<id>&ecran=<écran>` : 1.3.0 ouvre
  ///   l'espace sans changer d'onglet ; ici, [ecran] désigne l'écran.
  static PartnerAlert? fromUri(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    if ((segments.first == 'boutique' || segments.first == 'services') &&
        segments.length > 1 &&
        uri.queryParameters['a_la_une'] == '1' &&
        isUuid(segments[1])) {
      return PartnerAlert(businessId: segments[1].toLowerCase(), target: PartnerAlertTarget.dailyPick);
    }
    if (segments.first != 'partenaire') return null;
    final screen = switch (uri.queryParameters['ecran']) {
      'a-la-une' => PartnerAlertTarget.dailyPick,
      'catalogue' => PartnerAlertTarget.offers,
      'ma-boutique' => PartnerAlertTarget.shop,
      'inviter' => PartnerAlertTarget.invite,
      _ => null,
    };
    final target = screen ??
        switch (segments.length > 1 ? segments[1] : '') {
          'commandes' => PartnerAlertTarget.orders,
          'atelier' => PartnerAlertTarget.workshop,
          'livraisons' => PartnerAlertTarget.deliveries,
          _ => PartnerAlertTarget.appointments,
        };
    final business = uri.queryParameters['business'];
    final order = uri.queryParameters['commande'];
    return PartnerAlert(
      businessId: business == null || business.isEmpty ? null : business,
      target: target,
      orderId: order == null || order.isEmpty ? null : order,
    );
  }
}

/// Point d'entrée de l'espace partenaire : connexion, puis produits, commandes en
/// ligne et ordres de travail de la boutique choisie.
class PartnerScreen extends StatefulWidget {
  const PartnerScreen({super.key, this.alert});

  /// Alerte touchée : boutique et onglet à ouvrir
  final PartnerAlert? alert;

  @override
  State<PartnerScreen> createState() => _PartnerScreenState();
}

class _PartnerScreenState extends State<PartnerScreen> {
  final _session = PartnerSession.instance;
  late final Future<void> _restoring = _session.restore();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _restoring,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        return ListenableBuilder(
          listenable: Listenable.merge([_session, ClientAccount.instance]),
          // Un téléphone est soit celui d'un client, soit celui d'une boutique :
          // avec un compte client, pas de NOUVELLE connexion partenaire. Une
          // session partenaire déjà ouverte (téléphones qui avaient les deux
          // avant cette règle) reste prioritaire : le commerçant ne perd pas
          // son espace, et n'a pas à déconnecter son compte client (ce qui le
          // supprimerait sans moyen de le retrouver)
          builder: (context, _) => _session.isSignedIn
              ? _ProductsHome(
                  // Nouvelle instance à chaque compte : rien ne reste du précédent
                  key: ValueKey(_session.user?.id),
                  session: _session,
                  alert: widget.alert,
                )
              // Hors ligne au rafraîchissement du jeton : la session existe
              // toujours. Ne pas afficher l'écran de blocage, qui pousserait à
              // déconnecter le compte client
              : _session.restorePending
              ? _RestoreFailedView(session: _session)
              : ClientAccount.instance.hasAccount
              ? const _ClientConnectedView()
              : PartnerLoginScreen(session: _session),
        );
      },
    );
  }
}

/// Session partenaire enregistrée, mais jeton pas rafraîchi (réseau) : on
/// retente, sans rien effacer
class _RestoreFailedView extends StatefulWidget {
  const _RestoreFailedView({required this.session});

  final PartnerSession session;

  @override
  State<_RestoreFailedView> createState() => _RestoreFailedViewState();
}

class _RestoreFailedViewState extends State<_RestoreFailedView> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    await widget.session.restore();
    // Toujours hors ligne : le bouton redevient actif ; sinon l'écran est remplacé
    if (mounted) setState(() => _retrying = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Espace partenaire')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
          children: [
            Icon(Icons.cloud_off_rounded, size: 56, color: scheme.primary),
            const SizedBox(height: 16),
            Text('Connexion impossible', textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(
              'Votre espace partenaire est toujours connecté, mais le réseau ne répond pas. '
              'Vérifiez votre connexion et réessayez.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 28),
            FilledButton(
              onPressed: _retrying ? null : _retry,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: _retrying
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Réessayer'),
            ),
            // Espace partenaire = accueil de l'app : l'annuaire (en cache) reste accessible
            if (PartnerSession.partnerHome && !hasScreenBehind(context)) ...[
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => PartnerSession.partnerBrowsing.value = true,
                child: const Text(partnerDirectoryLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Connexion à l'espace partenaire refusée : un compte client est connecté sur
/// ce téléphone (une session partenaire déjà ouverte, elle, reste utilisable)
class _ClientConnectedView extends StatelessWidget {
  const _ClientConnectedView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Espace partenaire')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
          children: [
            Icon(Icons.storefront_outlined, size: 56, color: scheme.primary),
            const SizedBox(height: 16),
            Text(
              'Ce téléphone est connecté à un compte client',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              'L’espace partenaire et le compte client ne peuvent pas être utilisés sur le même téléphone. '
              'Pour gérer votre boutique ici, déconnectez d’abord le compte client : accueil, menu ☰, '
              '« Se déconnecter de ce téléphone ». Avant cela, créez un code de secours dans '
              '« Mon compte client » pour pouvoir le retrouver.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (PartnerSession.livreurRefusal != null) ...[
              const SizedBox(height: 16),
              Text(
                PartnerSession.livreurRefusal!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
              ),
            ],
            const SizedBox(height: 28),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: const Text('Retour à l’accueil'),
            ),
            // Exception : un livreur est aussi un client, il garde son compte client
            const SizedBox(height: 28),
            const Divider(),
            const SizedBox(height: 20),
            Text('Vous êtes livreur ?', textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Un livreur peut se connecter en gardant son compte client.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () => _openLivreurLogin(context, byPhone: true),
              icon: const Icon(Icons.delivery_dining_outlined),
              label: const Text('Connexion livreur par numéro'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _openLivreurLogin(context, byPhone: false),
              child: const Text('J’ai un compte livreur avec email'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Connexion livreur sur un téléphone qui a un compte client : vérifiée à la première
/// lecture des rôles (PartnerSession.livreurCheckPending)
void _openLivreurLogin(BuildContext context, {required bool byPhone}) {
  final session = PartnerSession.instance;
  PartnerSession.livreurCheckPending = true;
  PartnerSession.livreurRefusal = null;
  Navigator.of(context)
      .push(
        MaterialPageRoute<void>(
          builder: (_) => byPhone
              ? LivreurPhoneLoginScreen(session: session)
              : PartnerLoginScreen(session: session, livreurOnly: true),
        ),
      )
      .then((_) {
    // Abandon sans connexion : la vérification ne doit pas viser une connexion
    // ultérieure ordinaire (gérant, une fois le compte client déconnecté)
    if (session.user == null) PartnerSession.livreurCheckPending = false;
  });
}

enum _Visibility { online, hidden }

class _ProductsHome extends StatefulWidget {
  const _ProductsHome({super.key, required this.session, this.alert});

  final PartnerSession session;
  final PartnerAlert? alert;

  @override
  State<_ProductsHome> createState() => _ProductsHomeState();
}

class _ProductsHomeState extends State<_ProductsHome> {
  static const _lastBusinessKey = 'partner_business_id';

  late final _repository = PartnerRepository(widget.session.client);

  List<PartnerBusiness> _businesses = [];

  /// Boutiques où ce compte est seulement livreur (migration 204) : sans boutique
  /// gérable, l'espace se réduit à « Mes livraisons » (LivreurHome)
  List<PartnerBusiness> _livreurBusinesses = [];

  /// Droits « Gestion » par établissement, calculés par le serveur (migration 239).
  /// null : pas de réponse (hors ligne, migration absente) → rôles par défaut.
  Map<String, GestionAccess>? _gestionAccess;

  /// Boutiques que ce compte ne gère pas (staff…) mais où il a reçu un droit de
  /// gestion : sans boutique gérable, l'espace se réduit à « Gestion » (GestionHome)
  List<PartnerBusiness> _gestionBusinesses = [];

  /// Compte qui gère une boutique ET livre pour une autre : « Mes livraisons »
  /// ouvert (menu ou alerte « Nouvelle livraison »), à la place des onglets.
  /// [_livreurStartId] : boutique sur laquelle l'ouvrir.
  bool _livreurMode = false;
  String? _livreurStartId;

  /// Compte connecté par son numéro (migration 233) : un livreur, même sans boutique.
  /// [_needsLivreurName] : premier passage, son nom est demandé.
  bool _phoneLivreur = false;
  bool _needsLivreurName = false;
  bool _savingLivreurName = false;
  String? _livreurNameError;

  /// Compte sans email ni boutique gérable : connecté par numéro (livreur)
  bool get _isPhoneAccount {
    final user = widget.session.client.auth.currentUser;
    return (user?.email ?? '').isEmpty && (user?.phone ?? '').isNotEmpty;
  }

  /// Compte sans aucune boutique (inscrit dans l'app, email confirmé ensuite) :
  /// on propose de la créer, avec le nom saisi à l'inscription
  bool _hasNoBusiness = false;
  String _pendingName = '';
  BusinessKind _pendingKind = BusinessKind.boutique;
  bool _creating = false;
  bool _autoCreateTried = false;
  String? _createError;
  PartnerBusiness? _business;
  List<PartnerProduct> _products = [];
  List<PartnerCategory> _categories = [];
  bool _loading = true;
  String? _error;
  String _search = '';
  _Visibility _visibility = _Visibility.online;
  PartnerTab _tab = PartnerTab.shop;

  /// Pages des onglets du bas : balayage gauche ↔ droite, synchronisé avec la barre
  late final _pages = PageController()..addListener(_onPageScroll);

  /// Animation lancée par un toucher de la barre : les pages traversées ne changent pas l'onglet
  bool _animatingToTab = false;

  /// Balayage : l'onglet suit la page dès qu'elle passe la moitié de l'écran. Seul un
  /// geste du doigt compte : un saut (jumpToPage) ou une position ramenée dans les
  /// bornes quand les onglets changent (autre boutique) ne doit pas changer l'onglet
  /// choisi par le code — _syncPage remet ensuite la page sur lui.
  void _onPageScroll() {
    if (_animatingToTab || !_pages.hasClients) return;
    if (!_pages.position.isScrollingNotifier.value) return;
    final tabs = _tabs;
    final index = (_pages.page ?? 0).round().clamp(0, tabs.length - 1);
    if (tabs[index] != _tab) _showTab(tabs[index]);
  }

  /// Onglet affiché : un onglet nouveau cesse de pulser à sa première visite ;
  /// pendant la mise en route, chaque changement revérifie les étapes (téléphone
  /// saisi dans Ma boutique, prestation publiée…)
  void _showTab(PartnerTab tab) {
    setState(() => _tab = tab);
    final business = _business;
    if (business != null && _newTabs.remove(tab)) {
      unawaited(SharedPreferences.getInstance()
          .then((prefs) => PartnerNavStore(prefs).setNewTabs(business.id, _newTabs)));
    }
    if (_navPhase == PartnerNavPhase.onboarding) unawaited(_checkOnboarding());
  }

  /// Toucher d'un onglet de la barre : la page glisse jusqu'à lui
  Future<void> _goToTab(PartnerTab tab) async {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    _showTab(tab);
    if (!_pages.hasClients) return;
    _animatingToTab = true;
    try {
      await _pages.animateToPage(index, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    } finally {
      _animatingToTab = false;
    }
  }

  /// Onglet changé par le code (autre boutique, alerte de rendez-vous) ou pages
  /// reconstruites : la page affichée rejoint l'onglet, sans animation
  void _syncPage() {
    if (!mounted || _animatingToTab || !_pages.hasClients) return;
    if (_pages.position.isScrollingNotifier.value) return;
    final index = _tabs.indexOf(_tab);
    if (index >= 0 && (_pages.page ?? 0).round() != index) _pages.jumpToPage(index);
  }

  /// Commandes en ligne à encaisser ou à remettre (pastille de l'onglet)
  int _ordersTodo = 0;

  /// Demandes de rendez-vous sans réponse (pastille de l'onglet Atelier)
  int _appointmentsTodo = 0;

  /// Atelier ouvert sur « Rendez-vous » (alerte touchée)
  bool _openAppointments = false;

  /// État du menu latéral, relu à chaque ouverture : profil public (mise en
  /// route), prestations publiées, avis sans réponse. null = pas encore lu.
  ShopProfile? _setupProfile;
  int? _activeServices;
  int _unansweredReviews = 0;

  /// Livreurs qui ont encaissé des espèces (migration 219)
  List<LivreurCash> _livreursCash = const [];

  Future<void> _loadMenuState() async {
    final business = _business;
    if (business == null || !_ready) return;
    final access = PartnerMenuAccess(business.role);
    try {
      final results = await Future.wait<Object?>([
        access.seesSetupGuide ? _repository.shopProfile(business.id) : Future.value(null),
        access.seesSetupGuide && business.hasServices
            ? _repository.serviceItems(business.id)
            : Future.value(null),
        _repository.unansweredReviewCount(business.id).catchError((_) => 0),
        _repository.livreursCash(business.id).catchError((_) => <LivreurCash>[]),
        _repository.gestionAccess(),
      ]);
      if (!_isCurrent(business)) return;
      final services = results[1] as List<PartnerServiceItem>?;
      setState(() {
        _setupProfile = results[0] as ShopProfile?;
        _activeServices = services?.where((s) => s.isActive).length;
        _unansweredReviews = results[2] as int;
        _livreursCash = results[3] as List<LivreurCash>;
        // Droit accordé ou retiré depuis : le menu Gestion suit
        _gestionAccess = (results[4] as Map<String, GestionAccess>?) ?? _gestionAccess;
      });
    } catch (_) {
      // Hors ligne : le menu reste utilisable, sans la carte de mise en route
    }
  }

  List<PartnerSetupStep> get _setupSteps {
    final business = _business;
    if (business == null) return const [];
    return partnerSetupSteps(
      business: business,
      profile: _setupProfile,
      activeProducts: _products.where((p) => p.isActive).length,
      activeServices: _activeServices,
    );
  }

  Future<void> _openReviews() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => PartnerReviewsScreen(repository: _repository, business: business)),
    );
    await _loadMenuState();
  }

  /// Droits « Gestion » de ce compte sur [business] : ceux du serveur, sinon les
  /// rôles par défaut (hors ligne, migration 239 absente)
  GestionAccess _accessOf(PartnerBusiness business) {
    final server = _gestionAccess;
    return server == null ? GestionAccess.fromRole(business) : (server[business.id] ?? GestionAccess.none);
  }

  Future<void> _openDashboard() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DashboardScreen(repository: _repository, business: business, access: _accessOf(business)),
      ),
    );
  }

  Future<void> _openExpenses() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ExpensesScreen(repository: _repository, business: business, access: _accessOf(business)),
      ),
    );
  }

  Future<void> _openLivreursCash() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => LivreursCashScreen(repository: _repository, business: business)),
    );
    await _loadMenuState();
  }

  String? get _livreursCashLabel {
    final currency = _business?.currency ?? 'XOF';
    // L'un ne compense pas l'autre : ce ne sont pas les mêmes livreurs
    double total(double Function(LivreurCash l) of) => _livreursCash.fold(0, (sum, l) => sum + of(l));
    final due = total((l) => l.toPay ? 0 : l.due);
    final toPay = total((l) => l.toPay ? l.due : 0);
    if (due == 0 && toPay == 0) return 'Rien à recevoir';
    return [
      if (due > 0) '${formatCurrency(due, currency)} à recevoir',
      if (toPay > 0) '${formatCurrency(toPay, currency)} à payer',
    ].join(' · ');
  }

  Future<void> _openInviteClients() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => InviteClientsScreen(repository: _repository, business: business)),
    );
  }

  void _openSetupTarget(SetupTarget target) {
    var tab = switch (target) {
      SetupTarget.shop => PartnerTab.shop,
      SetupTarget.products => PartnerTab.products,
      SetupTarget.catalog => PartnerTab.catalog,
    };
    // Produits et prestations réunis dans Catalogue : sur la bonne partie
    if (tab != PartnerTab.shop && _tabs.contains(PartnerTab.offers)) {
      setState(() => _offersSection =
          target == SetupTarget.catalog ? OffersSection.services : OffersSection.products);
      tab = PartnerTab.offers;
    }
    if (_tabs.contains(tab)) unawaited(_goToTab(tab));
  }

  /// Onglet Catalogue (produits ET prestations) : partie affichée
  OffersSection _offersSection = OffersSection.products;

  /// Choix Produits / Prestations, gardé par boutique d'une ouverture à l'autre
  void _setOffersSection(OffersSection section) {
    setState(() => _offersSection = section);
    final business = _business;
    if (business == null) return;
    unawaited(SharedPreferences.getInstance()
        .then((prefs) => PartnerNavStore(prefs).setOffersSection(business.id, section)));
  }

  /// Liste des produits à l'écran : onglet Produits, ou Catalogue sur « Produits »
  bool get _showsProducts =>
      _tab == PartnerTab.products || (_tab == PartnerTab.offers && _offersSection == OffersSection.products);

  /// Ce téléphone reçoit les alertes de la boutique choisie (nouvelle demande de
  /// rendez-vous). Permission demandée ici : l'espace partenaire est le bon moment.
  /// Abonne ce téléphone aux alertes de la boutique ouverte : nouvelles commandes
  /// en ligne, demandes de prestation et de rendez-vous (migrations 186, 205)
  Future<void> _registerAlerts(PartnerBusiness business) async {
    try {
      final token = await PushService.instance.deviceToken();
      if (token == null) return;
      await _repository.registerPartnerPushDevice(business.id, token, PushService.instance.platform);
    } catch (_) {
      // Migration 186 absente ou hors ligne : alertes indisponibles, l'espace fonctionne
    }
  }

  /// Diagnostic + test des notifications. Au retour, ce téléphone est réabonné aux
  /// alertes de la boutique : la permission a pu être accordée entre-temps.
  Future<void> _openNotifications() async {
    final business = _business;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => NotificationsScreen(
          // Résumé du matin : responsables de la boutique (migration 260)
          extra: business != null && const {'owner', 'admin', 'manager'}.contains(business.role)
              ? MorningSummarySwitch(repository: _repository, business: business)
              : null,
          enabledMessage: business == null
              ? 'Ce téléphone peut recevoir les notifications d’ELM Boutique.'
              : business.hasServices && !business.sellsProducts
                  ? 'Ce téléphone sera prévenu de chaque nouvelle demande de prestation ou de rendez-vous.'
                  : 'Ce téléphone sera prévenu de chaque nouvelle commande en ligne.',
        ),
      ),
    );
    final current = _business;
    if (current != null) await _registerAlerts(current);
  }

  /// Abonnement du propriétaire de la boutique active (get_my_subscription) :
  /// expiré ou absent, l'espace est bloqué comme le dashboard web (→ /billing)
  PartnerSubscription? _subscription;
  SubscriptionStatus _subscriptionStatus = SubscriptionStatus.none;
  bool _checkingSubscription = false;

  /// Revérifie au retour dans l'app (renouvellement fait sur le web entre-temps)
  /// et à l'instant où la période en cours se termine
  AppLifecycleListener? _lifecycle;
  Timer? _expiryTimer;

  bool get _blocked =>
      _subscriptionStatus == SubscriptionStatus.expired || _subscriptionStatus == SubscriptionStatus.none;

  /// Onglets selon l'activité : boutique → Produits + Commandes ; services →
  /// Atelier + Prestations (avant Produits si c'est l'activité principale). Ma boutique
  /// toujours en premier (ce que voient les clients) ; l'espace s'ouvre sur le premier onglet de
  /// travail (partnerHomeTab).
  /// 5 au plus : la barre du bas reste lisible.
  ///
  /// Boutique neuve (mise en route) : seulement les onglets qui la préparent ;
  /// Commandes et Atelier arrivent quand elle peut recevoir des clients, ou dès
  /// qu'ils ont quelque chose à traiter.
  List<PartnerTab> get _tabs {
    final b = _business;
    return partnerTabs(
      sellsProducts: b?.sellsProducts ?? true,
      hasServices: b?.hasServices ?? false,
      serviceFirst: b?.isServiceFirst ?? false,
      onboarding: _navPhase == PartnerNavPhase.onboarding,
      pendingWork: {
        if (_ordersTodo > 0) PartnerTab.orders,
        if (_appointmentsTodo > 0 || _workshopOpen > 0) PartnerTab.workshop,
      },
    );
  }

  /// Étape de navigation de la boutique active (mémorisée sur ce téléphone)
  PartnerNavPhase _navPhase = PartnerNavPhase.full;

  /// Onglets apparus récemment : ils pulsent jusqu'à leur première visite
  Set<PartnerTab> _newTabs = {};

  /// Ordres de travail ouverts (créés depuis le web) : rendent l'Atelier visible
  /// même pendant la mise en route
  int _workshopOpen = 0;

  bool _checkingOnboarding = false;

  /// Mise en route : relit les étapes et le travail en attente ; débloque la
  /// navigation complète quand l'essentiel est fait
  Future<void> _checkOnboarding() async {
    final business = _business;
    if (business == null || _navPhase != PartnerNavPhase.onboarding || _checkingOnboarding) return;
    _checkingOnboarding = true;
    final before = _tabs.toSet();
    try {
      await _loadMenuState();
      final results = await Future.wait<int>([
        business.sellsProducts
            ? _repository.openBoutiqueOrderCount(business.id)
            : Future.value(0),
        business.hasServices
            ? _repository.appointments(business.id).then((a) {
                final now = DateTime.now();
                return a.where((x) => x.awaitsShop(now)).length;
              })
            : Future.value(0),
        business.hasServices
            ? _repository.openServiceOrders(business.id).then((o) => o.length)
            : Future.value(0),
      ].map((f) => f.catchError((_) => 0)));
      if (!_isCurrent(business) || _navPhase != PartnerNavPhase.onboarding) return;
      setState(() {
        _ordersTodo = results[0];
        _appointmentsTodo = results[1];
        _workshopOpen = results[2];
      });
      if (partnerSetupEssentialsDone(_setupSteps)) {
        await _unlockFullNav(announce: true);
      } else {
        // Onglet apparu pour du travail en attente : le faire remarquer aussi
        final appeared = _tabs.toSet().difference(before);
        if (appeared.isNotEmpty) await _markNew(business, appeared);
      }
    } finally {
      _checkingOnboarding = false;
    }
  }

  Future<void> _markNew(PartnerBusiness business, Set<PartnerTab> tabs) async {
    if (!_isCurrent(business)) return;
    setState(() => _newTabs = {..._newTabs, ...tabs});
    final prefs = await SharedPreferences.getInstance();
    await PartnerNavStore(prefs).setNewTabs(business.id, _newTabs);
  }

  /// Passe à la navigation complète. L'onglet affiché reste le même (les
  /// nouveaux s'insèrent autour, l'ordre ne change pas) ; les ajoutés pulsent.
  Future<void> _unlockFullNav({required bool announce}) async {
    final business = _business;
    if (business == null || _navPhase == PartnerNavPhase.full) return;
    final before = _tabs.toSet();
    setState(() => _navPhase = PartnerNavPhase.full);
    final added = _tabs.toSet().difference(before);
    final prefs = await SharedPreferences.getInstance();
    await PartnerNavStore(prefs).setPhase(business.id, PartnerNavPhase.full);
    if (added.isNotEmpty) await _markNew(business, added);
    if (!announce || added.isEmpty || !mounted) return;
    final names = added.map((t) => t == PartnerTab.orders ? 'Commandes' : 'Atelier').join(' et ');
    _toast('Votre boutique est prête à recevoir des clients : $names ${added.length > 1 ? 'sont' : 'est'} maintenant dans la barre du bas.');
  }

  @override
  void initState() {
    super.initState();
    CrashReporting.setPartnerMode(true);
    _lifecycle = AppLifecycleListener(onResume: () {
      // « Mes livraisons » ouvert : ses lectures suivent la boutique livrée (en-tête
      // partagé) ; la boutique gérée est relue au retour (_exitLivreurMode)
      if (_livreurMode) return;
      unawaited(_checkSubscription());
      unawaited(_navPhase == PartnerNavPhase.onboarding ? _checkOnboarding() : _loadMenuState());
      // Alertes traitées entre-temps (web, autre téléphone) : retirées de la barre
      if (_business != null) unawaited(PartnerAlertCleanup.sweep(_repository));
    });
    _loadBusinesses();
  }

  @override
  void dispose() {
    CrashReporting.setPartnerMode(false);
    _pages.dispose();
    _lifecycle?.dispose();
    _expiryTimer?.cancel();
    super.dispose();
  }

  void _applySubscription(PartnerSubscription? sub) {
    _subscription = sub;
    _subscriptionStatus = PartnerSubscription.effectiveStatus(sub);
    _expiryTimer?.cancel();
    final end = sub?.endsAt;
    if (_blocked || end == null) return;
    final wait = end.difference(DateTime.now()) + const Duration(seconds: 1);
    // Au-delà de quelques semaines, le retour dans l'app suffit à revérifier
    if (wait > Duration.zero && wait < const Duration(days: 20)) {
      _expiryTimer = Timer(wait, () {
        if (mounted) setState(() => _applySubscription(_subscription));
      });
    }
  }

  /// Relit l'abonnement sans recharger la boutique. Hors ligne, on garde le dernier
  /// statut connu : une coupure réseau ne bloque pas l'espace.
  Future<void> _checkSubscription({bool manual = false}) async {
    final business = _business;
    if (business == null || _loading || _checkingSubscription) return;
    setState(() => _checkingSubscription = true);
    try {
      final sub = await _repository.subscription(business.id);
      // Autre boutique ouverte pendant la vérification : son propre chargement fait foi
      if (!mounted || _business?.id != business.id) return;
      final wasBlocked = _blocked;
      setState(() => _applySubscription(sub));
      if (manual && _blocked) _toast('Abonnement toujours inactif.');
      if (wasBlocked && !_blocked) _toast('Abonnement actif. Bon retour !');
    } on AuthException {
      await widget.session.signOut();
    } catch (_) {
      if (manual) _toast('Vérification impossible. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _checkingSubscription = false);
    }
  }

  /// Premier passage d'un livreur connecté par numéro : crée son profil (code LV-…)
  Future<void> _saveLivreurName(String name) async {
    setState(() {
      _savingLivreurName = true;
      _livreurNameError = null;
    });
    try {
      final attached = await widget.session.livreurSignIn(name: name);
      if (!mounted) return;
      await _loadBusinesses();
      if (mounted && attached > 0) {
        showPartnerToast(
          context,
          attached == 1
              ? 'Un client vous a choisi pour sa livraison'
              : '$attached clients vous ont choisi pour leur livraison',
        );
      }
    } on AuthException {
      await widget.session.signOut();
    } catch (_) {
      if (mounted) setState(() => _livreurNameError = 'Enregistrement impossible. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _savingLivreurName = false);
    }
  }

  Future<void> _loadBusinesses() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<Object?>([_repository.myBusinesses(), _repository.gestionAccess()]);
      final all = results[0] as List<PartnerBusiness>;
      final gestion = results[1] as Map<String, GestionAccess>?;
      final manageable = all.where((b) => b.canManageProducts).toList();
      // Staff avec un droit de gestion accordé (jamais les livreurs)
      final gestionOnly = gestion == null
          ? <PartnerBusiness>[]
          : all
              .where((b) => !b.canManageProducts && b.role != 'livreur' && (gestion[b.id]?.any ?? false))
              .toList();
      final prefs = await SharedPreferences.getInstance();
      // Nom choisi à l'inscription : sur ce téléphone, sinon dans le compte (inscrit ici
      // puis email confirmé, ou première connexion sur un autre appareil)
      final meta = widget.session.client.auth.currentUser?.userMetadata ?? const {};
      final pendingName = prefs.getString(pendingBusinessNameKey) ?? (meta['business_name'] as String?)?.trim() ?? '';
      final pendingSector = prefs.getString(pendingBusinessKindKey) ?? meta['business_sector'] as String?;
      // Connecté par numéro (migration 233) : livreur, profil créé au premier passage ;
      // chaque connexion rattache aussi les commandes où un client l'a invité
      var phoneLivreur = false;
      var needsName = false;
      if (_isPhoneAccount) {
        try {
          await widget.session.livreurSignIn();
          phoneLivreur = true;
        } on LivreurNameRequired {
          needsName = true;
        }
      }
      // Connexion livreur depuis un téléphone qui a un compte client : seul un compte
      // livreur y a droit (exception à « un téléphone = une boutique ou un client »)
      if (PartnerSession.livreurCheckPending) {
        PartnerSession.livreurCheckPending = false;
        final isLivreur = _isPhoneAccount || all.any((b) => b.role == 'livreur');
        if (manageable.isNotEmpty || gestionOnly.isNotEmpty || !isLivreur) {
          PartnerSession.livreurRefusal = manageable.isNotEmpty || gestionOnly.isNotEmpty
              ? 'Ce compte gère une boutique : il ne peut pas être connecté sur un téléphone qui a un compte client.'
              : 'Ce compte n’est livreur d’aucune boutique. Demandez à la boutique de vous inviter comme livreur, '
                  'ou connectez-vous par numéro.';
          await widget.session.signOut();
          return;
        }
      }
      unawaited(PartnerSession.setTeamBusinesses(all.where((b) => b.role != 'livreur').map((b) => b.id)));
      if (!mounted) return;
      setState(() {
        _businesses = manageable;
        _livreurBusinesses = all.where((b) => b.role == 'livreur').toList();
        _gestionAccess = gestion;
        _gestionBusinesses = gestionOnly;
        _hasNoBusiness = all.isEmpty;
        _pendingName = pendingName;
        _pendingKind = BusinessKind.fromSector(pendingSector);
        _phoneLivreur = phoneLivreur;
        _needsLivreurName = needsName;
      });
      // Équipe d'une boutique : l'espace partenaire sera l'accueil au prochain lancement
      unawaited(PartnerSession.setTeamHome(manageable.isNotEmpty || gestionOnly.isNotEmpty));
      unawaited(PartnerSession.setLivreurOnly(manageable.isEmpty &&
          gestionOnly.isEmpty &&
          (_livreurBusinesses.isNotEmpty || phoneLivreur || needsName)));
      if (manageable.isEmpty) {
        if (!mounted) return;
        setState(() => _loading = false);
        // Inscription faite dans l'app : l'établissement se crée tout seul à la première
        // connexion (une fois : en cas d'échec, le formulaire reste pour réessayer)
        if (all.isEmpty && pendingName.isNotEmpty && !_autoCreateTried && !_isPhoneAccount) {
          _autoCreateTried = true;
          await _createBoutique(pendingName, _pendingKind);
        }
        return;
      }
      final alert = widget.alert;
      // « Nouvelle livraison » d'une boutique où ce compte est livreur : « Mes
      // livraisons » directement ; la boutique gérée se charge au retour
      if (alert != null &&
          alert.target == PartnerAlertTarget.deliveries &&
          _livreurBusinesses.any((b) => b.id == alert.businessId)) {
        final lastManaged = prefs.getString(_lastBusinessKey);
        setState(() {
          _business = manageable.firstWhere((b) => b.id == lastManaged, orElse: () => manageable.first);
          _loading = false;
          _livreurMode = true;
          _livreurStartId = alert.businessId;
        });
        return;
      }
      final lastId = alert?.businessId ?? prefs.getString(_lastBusinessKey);
      final initial = manageable.firstWhere((b) => b.id == lastId, orElse: () => manageable.first);
      await _selectBusiness(initial);
      if (mounted && alert != null && alert.businessId == initial.id) await _openAlert(alert);
    } on AuthException {
      await widget.session.signOut();
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Impossible de charger vos boutiques. Vérifiez votre connexion.';
        });
      }
    }
  }

  /// Alerte touchée : l'onglet concerné (une commande ou une demande arrive : la
  /// boutique reçoit déjà des clients, la navigation complète s'affiche)
  Future<void> _openAlert(PartnerAlert alert) async {
    // Résumé du matin (migration 260) : l'écran du conseil, sans changer la navigation
    switch (alert.target) {
      case PartnerAlertTarget.dailyPick || PartnerAlertTarget.offers:
        final business = _business;
        // Carte « À la une » : en haut de la liste des produits en ligne (des
        // prestations pour un établissement sans produits)
        if (alert.target == PartnerAlertTarget.dailyPick) setState(() => _visibility = _Visibility.online);
        _openSetupTarget(business == null || business.sellsProducts ? SetupTarget.products : SetupTarget.catalog);
        return;
      case PartnerAlertTarget.shop:
        _openSetupTarget(SetupTarget.shop);
        return;
      case PartnerAlertTarget.invite:
        await _openInviteClients();
        return;
      default:
        break;
    }
    final tab = switch (alert.target) {
      PartnerAlertTarget.orders => PartnerTab.orders,
      PartnerAlertTarget.appointments || PartnerAlertTarget.workshop => PartnerTab.workshop,
      _ => null,
    };
    if (tab == null) return;
    if (_navPhase == PartnerNavPhase.onboarding) await _unlockFullNav(announce: false);
    if (!mounted || !_tabs.contains(tab)) return;
    setState(() {
      _tab = tab;
      _openAppointments = alert.target == PartnerAlertTarget.appointments;
    });
    final orderId = alert.orderId;
    if (tab != PartnerTab.orders || orderId == null) return;
    try {
      final order = await _repository.boutiqueOrder(orderId);
      final business = _business;
      if (order == null || business == null || !mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => PartnerOrderScreen(repository: _repository, business: business, order: order),
        ),
      );
    } catch (_) {
      // Hors ligne : l'onglet Commandes reste ouvert
    }
  }

  Future<void> _createBoutique(String name, BusinessKind kind) async {
    setState(() {
      _creating = true;
      _createError = null;
    });
    try {
      // Même identifiant à chaque essai jusqu'au succès : « Réessayer » après une
      // coupure renvoie l'établissement déjà créé, jamais un second (migration 256)
      await _repository.createBusiness(name, sector: kind.sector, requestId: await pendingBusinessRequestId());
      await clearPendingBusiness();
      if (!mounted) return;
      setState(() => _creating = false);
      await _loadBusinesses();
    } catch (_) {
      if (mounted) {
        setState(() {
          _creating = false;
          _createError = 'Création impossible. Vérifiez votre connexion et réessayez.';
        });
      }
    }
  }

  /// Nom ou logo modifié dans « Ma boutique »
  void _onBusinessChanged(PartnerBusiness updated) {
    setState(() {
      _business = updated;
      _businesses = [for (final b in _businesses) b.id == updated.id ? updated : b];
    });
  }

  Future<void> _openAccountDeletion() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AccountDeletionScreen(session: widget.session)),
    );
  }

  Future<void> _selectBusiness(PartnerBusiness business) async {
    final changed = business.id != _business?.id;
    setState(() {
      _business = business;
      _loading = true;
      _error = null;
      _ordersTodo = 0;
      _appointmentsTodo = 0;
      _workshopOpen = 0;
      if (changed) {
        _setupProfile = null;
        _activeServices = null;
        _unansweredReviews = 0;
        _livreursCash = const [];
      }
      // Catalogue : l'activité principale d'abord
      if (changed) _offersSection = business.isServiceFirst ? OffersSection.services : OffersSection.products;
      // Autre boutique : premier onglet le temps du chargement, puis son onglet de
      // travail (partnerHomeTab, une fois l'étape de navigation connue)
      if (changed || !_tabs.contains(_tab)) _tab = _tabs.first;
    });
    try {
      await _repository.activate(business.id);
      final results = await Future.wait([
        _repository.products(business.id),
        _repository.categories(business.id),
        _repository.subscription(business.id),
      ]);
      // Autre boutique choisie pendant le chargement : son propre chargement fait foi
      if (!_isCurrent(business)) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastBusinessKey, business.id);
      unawaited(_registerAlerts(business));
      final products = results[0] as List<PartnerProduct>;
      final phase = await _navPhaseFor(business, PartnerNavStore(prefs), products.length);
      if (!mounted || !_isCurrent(business)) return;
      setState(() {
        _products = products;
        _categories = results[1] as List<PartnerCategory>;
        _applySubscription(results[2] as PartnerSubscription?);
        _navPhase = phase;
        _newTabs = PartnerNavStore(prefs).newTabs(business.id);
        // Catalogue : la partie choisie la dernière fois sur ce téléphone
        if (changed) _offersSection = PartnerNavStore(prefs).offersSection(business.id) ?? _offersSection;
        // Boutique ouverte : sur le travail du jour (Commandes / Atelier), pas sur les
        // réglages ; Ma boutique reste l'accueil de la mise en route
        if (changed) _tab = partnerHomeTab(_tabs);
      });
      Analytics.setActivity(products: business.sellsProducts, services: business.hasServices);
      if (phase == PartnerNavPhase.onboarding) unawaited(_checkOnboarding());
    } on AuthException {
      await widget.session.signOut();
    } on PartnerException catch (e) {
      // Compte retiré de la boutique : le dire, plutôt qu'un faux problème de connexion
      if (_isCurrent(business)) setState(() => _error = e.message);
    } catch (_) {
      if (_isCurrent(business)) {
        setState(() => _error = 'Impossible de charger les produits. Vérifiez votre connexion.');
      }
    } finally {
      if (_isCurrent(business)) setState(() => _loading = false);
    }
    // Point sur ☰ (avis sans réponse, argent chez les livreurs) dès l'ouverture,
    // sans attendre que le menu soit ouvert ; la mise en route le relit elle-même
    if (_isCurrent(business) && _ready && _navPhase == PartnerNavPhase.full) unawaited(_loadMenuState());
  }

  /// Quelque chose attend dans le menu : avis sans réponse, argent à recevoir ou à
  /// payer aux livreurs — un point sur ☰ invite à l'ouvrir
  bool get _menuNeedsAttention =>
      _unansweredReviews > 0 || _livreursCash.any((l) => l.due != 0);

  /// Étape de navigation : mémorisée, sinon décidée une fois (boutique neuve ou
  /// non). Un gérant a toujours la navigation complète.
  Future<PartnerNavPhase> _navPhaseFor(PartnerBusiness business, PartnerNavStore nav, int productCount) async {
    if (!PartnerMenuAccess(business.role).seesSetupGuide) return PartnerNavPhase.full;
    final known = nav.phase(business.id);
    if (known != null) return known;
    int? services;
    if (business.hasServices) {
      try {
        services = (await _repository.serviceItems(business.id)).length;
      } catch (_) {
        // Hors ligne : dans le doute, navigation complète (et rien de mémorisé)
        return PartnerNavPhase.full;
      }
    }
    final phase = initialNavPhase(role: business.role, productCount: productCount, serviceCount: services);
    await nav.setPhase(business.id, phase);
    return phase;
  }

  /// [business] est toujours la boutique affichée (pas d'autre choix entre-temps)
  bool _isCurrent(PartnerBusiness business) => mounted && _business?.id == business.id;

  Future<void> _refresh() async {
    final business = _business;
    if (business == null) return;
    try {
      final results = await Future.wait([
        _repository.products(business.id),
        _repository.categories(business.id),
      ]);
      // Boutique changée pendant l'actualisation : ne pas afficher ses produits sous une autre
      if (_isCurrent(business)) {
        setState(() {
          _products = results[0] as List<PartnerProduct>;
          _categories = results[1] as List<PartnerCategory>;
        });
        if (_navPhase == PartnerNavPhase.onboarding) unawaited(_checkOnboarding());
      }
    } catch (_) {
      if (_isCurrent(business)) _toast('Actualisation impossible. Vérifiez votre connexion.');
    }
  }

  Future<void> _chooseBusiness() async {
    final picked = await showModalBottomSheet<PartnerBusiness>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Choisir une boutique')),
            for (final b in _businesses)
              ListTile(
                leading: BoutiqueLogo(url: b.logoUrl, size: 40),
                title: Text(b.name),
                trailing: b.id == _business?.id ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.of(context).pop(b),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && picked.id != _business?.id) await _selectBusiness(picked);
  }

  /// Cet espace est l'accueil de l'app (rien derrière lui)
  bool get _isAppHome => PartnerSession.partnerHome && !hasScreenBehind(context);

  /// Accueil de l'app : l'annuaire s'affiche à sa place jusqu'au retour (HomeScreen)
  void _openShops() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    PartnerSession.partnerBrowsing.value = true;
  }

  /// « Mes livraisons » (menu) : boutiques où ce compte est livreur
  void _openDeliveries() {
    setState(() {
      _livreurMode = true;
      _livreurStartId = null;
    });
  }

  /// Retour de « Mes livraisons » : la boutique gérée est réactivée et relue
  /// (l'en-tête de la RLS suivait la boutique livrée)
  Future<void> _exitLivreurMode() async {
    setState(() => _livreurMode = false);
    final business = _business ?? (_businesses.isEmpty ? null : _businesses.first);
    if (business != null) await _selectBusiness(business);
  }

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Se déconnecter ?'),
        content: const Text('Vous resterez connecté sur le site et la caisse ELM.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Se déconnecter')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await runWithBusyDialog(context, 'Déconnexion…', widget.session.signOut);
  }

  /// Abonnement expiré : les commandes déjà passées se terminent (encaisser, livrer) ;
  /// les clients ne peuvent plus en passer de nouvelles (migration 253)
  Future<void> _openRemainingOrders(PartnerBusiness business) => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Commandes en cours')),
            body: PartnerOrdersTab(repository: _repository, business: business, onTodoCount: (_) {}),
          ),
        ),
      );

  Future<void> _openForm([PartnerProduct? product]) async {
    final business = _business;
    if (business == null) return;
    final saved = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ProductFormScreen(
          repository: _repository,
          business: business,
          categories: _categories,
          product: product,
        ),
      ),
    );
    if (saved == null || !mounted) return;
    _toast(saved);
    await _refresh();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  List<PartnerProduct> get _visible {
    final query = _search.trim().toLowerCase();
    return _products.where((p) {
      if (p.isActive != (_visibility == _Visibility.online)) return false;
      return query.isEmpty || p.name.toLowerCase().contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    // Premier passage d'un livreur connecté par numéro : son nom, puis « Mes livraisons »
    if (!_loading && _needsLivreurName) {
      return _LivreurNameForm(
        busy: _savingLivreurName,
        error: _livreurNameError,
        onSubmit: _saveLivreurName,
        onSignOut: _signOut,
      );
    }
    // Staff avec des droits de gestion, sans boutique gérable : espace « Gestion »
    if (!_loading && _error == null && _businesses.isEmpty && _gestionBusinesses.isNotEmpty && !_livreurMode) {
      return GestionHome(
        repository: _repository,
        businesses: _gestionBusinesses,
        access: _gestionAccess ?? const {},
        displayName: partnerDisplayName(widget.session.user),
        email: widget.session.user?.email,
        onSignOut: _signOut,
        onSessionExpired: widget.session.signOut,
        onNotifications: _openNotifications,
        onDeleteAccount: _openAccountDeletion,
        onOpenDeliveries: _livreurBusinesses.isEmpty ? null : () => setState(() => _livreurMode = true),
        onOpenShops: _isAppHome ? _openShops : null,
      );
    }
    final livreurOnly = !_loading &&
        _error == null &&
        _businesses.isEmpty &&
        _gestionBusinesses.isEmpty &&
        (_livreurBusinesses.isNotEmpty || _phoneLivreur);
    if (livreurOnly || (_livreurMode && _livreurBusinesses.isNotEmpty)) {
      return LivreurHome(
        repository: _repository,
        displayName: partnerDisplayName(widget.session.user),
        businesses: _livreurBusinesses,
        initialBusinessId: livreurOnly ? widget.alert?.businessId : _livreurStartId,
        email: widget.session.user?.email?.isNotEmpty == true
            ? widget.session.user?.email
            : widget.session.user?.phone == null
                ? null
                : '+${widget.session.user!.phone}',
        onSignOut: _signOut,
        onSessionExpired: widget.session.signOut,
        onNotifications: _openNotifications,
        onExit: livreurOnly ? null : () => unawaited(_exitLivreurMode()),
        // Retour vers la boutique gérée, sinon vers l'espace Gestion
        exitLabel: livreurOnly ? null : _business?.name ?? (_gestionBusinesses.isNotEmpty ? 'la gestion' : null),
        exitToGestion: !livreurOnly && _business == null && _gestionBusinesses.isNotEmpty,
        onDeleteAccount: _openAccountDeletion,
        // Accueil de l'app : l'annuaire n'est pas derrière, on le rouvre à sa place
        onOpenShops: livreurOnly && PartnerSession.livreurOnly.value ? _openShops : null,
      );
    }
    // Livreur au lancement : pas l'espace boutique le temps du chargement
    if (_loading && PartnerSession.livreurOnly.value) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final business = _business;
    if (!_loading && business != null) Analytics.screenOf(context, partnerTabScreen(_tab, _offersSection));
    return Scaffold(
      appBar: AppBar(
        leading: !_ready
            ? null
            : Builder(
                builder: (context) => IconButton(
                  tooltip: _menuNeedsAttention ? 'Menu, des éléments à traiter' : 'Menu',
                  icon: Badge(
                    isLabelVisible: _menuNeedsAttention,
                    smallSize: 9,
                    child: const Icon(Icons.menu_rounded),
                  ),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
        titleSpacing: _businesses.length > 1 ? 4 : null,
        title: _businesses.length > 1
            ? TextButton.icon(
                onPressed: _chooseBusiness,
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.expand_more_rounded),
                label: Text(business?.name ?? 'Ma boutique', overflow: TextOverflow.ellipsis),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.onSurface,
                  textStyle: Theme.of(context).textTheme.titleLarge,
                ),
              )
            : Text(business?.name ?? 'Espace partenaire'),
      ),
      drawer: PartnerDrawer(
        user: widget.session.user,
        // Boutique prête seulement : chargement, abonnement expiré ou aucune
        // boutique → menu réduit au compte, à l'aide et à la déconnexion
        business: _ready ? business : null,
        businessCount: _businesses.length,
        subscription: _subscription,
        setupSteps: _ready ? _setupSteps : const [],
        unansweredReviews: _unansweredReviews,
        onSwitchBusiness: _chooseBusiness,
        onOpenDeliveries: _livreurBusinesses.isEmpty || _businesses.isEmpty ? null : _openDeliveries,
        onOpenLivreursCash: _ready && _livreursCash.isNotEmpty ? _openLivreursCash : null,
        livreursCashLabel: _livreursCashLabel,
        onOpenDashboard: _ready && business != null && _accessOf(business).dashboard
            ? _openDashboard
            : null,
        onOpenExpenses: _ready && business != null && _accessOf(business).viewExpenses
            ? _openExpenses
            : null,
        onOpenTarget: _openSetupTarget,
        onOpenReviews: _openReviews,
        onInviteClients: _openInviteClients,
        onNotifications: _openNotifications,
        onContact: () => showContactSheet(context),
        onDeleteAccount: _openAccountDeletion,
        onSignOut: _signOut,
        onLeave: hasScreenBehind(context) ? () => Navigator.of(context).maybePop() : null,
        onOpenShops: _isAppHome ? _openShops : null,
        onShowAllTabs: _ready && _navPhase == PartnerNavPhase.onboarding
            ? () => unawaited(_unlockFullNav(announce: true))
            : null,
        canRenewInApp: _canLinkToBilling,
        onRenew: _openBilling,
      ),
      onDrawerChanged: (open) {
        if (!open) return;
        unawaited(_navPhase == PartnerNavPhase.onboarding ? _checkOnboarding() : _loadMenuState());
      },
      floatingActionButton: !_ready || !_showsProducts
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Ajouter un produit'),
            ),
      bottomNavigationBar: _ready ? _buildNavigationBar() : null,
      body: _ready ? _buildTabs(business!) : _buildBody(),
    );
  }

  /// Boutique chargée : onglets disponibles
  bool get _ready =>
      _business != null &&
      !_loading &&
      _error == null &&
      !_hasNoBusiness &&
      _businesses.isNotEmpty &&
      !_blocked;

  Widget _buildNavigationBar() {
    final tabs = _tabs;
    // Mêmes icônes, libellés et ordre en mise en route et en navigation complète :
    // seuls des onglets s'ajoutent, et les nouveaux pulsent jusqu'à leur visite
    Widget icon(PartnerTab tab, IconData data, {int badge = 0}) => PulseHighlight(
          active: _newTabs.contains(tab),
          child: Badge(isLabelVisible: badge > 0, label: Text('$badge'), child: Icon(data)),
        );
    NavigationDestination destination(PartnerTab tab, IconData outlined, IconData filled, String label,
            {int badge = 0}) =>
        NavigationDestination(
          icon: icon(tab, outlined, badge: badge),
          selectedIcon: icon(tab, filled, badge: badge),
          label: label,
        );
    return NavigationBar(
      selectedIndex: tabs.indexOf(_tab).clamp(0, tabs.length - 1),
      onDestinationSelected: (index) => _goToTab(tabs[index]),
      destinations: [
        for (final tab in tabs)
          switch (tab) {
            PartnerTab.products =>
              destination(tab, Icons.inventory_2_outlined, Icons.inventory_2_rounded, 'Produits'),
            PartnerTab.orders => destination(
                tab, Icons.receipt_long_outlined, Icons.receipt_long_rounded, 'Commandes',
                badge: _ordersTodo),
            PartnerTab.workshop => destination(
                tab, Icons.handyman_outlined, Icons.handyman_rounded, 'Atelier',
                badge: _appointmentsTodo),
            PartnerTab.catalog =>
              destination(tab, Icons.design_services_outlined, Icons.design_services_rounded, 'Prestations'),
            PartnerTab.shop => destination(tab, Icons.storefront_outlined, Icons.storefront_rounded, 'Ma boutique'),
            PartnerTab.offers =>
              destination(tab, Icons.category_outlined, Icons.category_rounded, 'Catalogue'),
          },
      ],
    );
  }

  /// Catalogue : produits et prestations dans un seul onglet, avec un choix en haut.
  /// Les deux listes restent en mémoire (recherche et position gardées).
  Widget _buildOffers(PartnerBusiness business) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<OffersSection>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: OffersSection.products,
                  icon: Icon(Icons.inventory_2_outlined),
                  label: Text('Produits'),
                ),
                ButtonSegment(
                  value: OffersSection.services,
                  icon: Icon(Icons.design_services_outlined),
                  label: Text('Prestations'),
                ),
              ],
              selected: {_offersSection},
              onSelectionChanged: (s) => _setOffersSection(s.first),
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _offersSection.index,
            children: [
              _buildBody(),
              PartnerServiceCatalogTab(
                key: ValueKey('catalog-${business.id}'),
                repository: _repository,
                business: business,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTabs(PartnerBusiness business) {
    final tabs = _tabs;
    // Pages qui glissent au balayage. Toutes construites et gardées en mémoire (cache
    // de la largeur de tous les onglets) : chaque onglet garde sa liste et sa position,
    // et les commandes / rendez-vous se chargent dès l'ouverture pour les pastilles
    // « à traiter » — un PageView ne construirait que la page visible.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPage());
    final pages = <Widget>[
        for (final tab in tabs)
          switch (tab) {
            PartnerTab.products => _buildBody(),
            PartnerTab.offers => _buildOffers(business),
            PartnerTab.orders => PartnerOrdersTab(
                key: ValueKey('orders-${business.id}'),
                repository: _repository,
                business: business,
                onTodoCount: (count) {
                  if (mounted && count != _ordersTodo) setState(() => _ordersTodo = count);
                },
              ),
            PartnerTab.workshop => PartnerWorkshopTab(
                key: ValueKey('workshop-${business.id}'),
                repository: _repository,
                business: business,
                initialAppointments: _openAppointments,
                onPendingCount: (count) {
                  if (mounted && count != _appointmentsTodo) setState(() => _appointmentsTodo = count);
                },
              ),
            PartnerTab.catalog => PartnerServiceCatalogTab(
                key: ValueKey('catalog-${business.id}'),
                repository: _repository,
                business: business,
              ),
            PartnerTab.shop => ShopSettingsTab(
                key: ValueKey('shop-${business.id}'),
                repository: _repository,
                business: business,
                onBusinessChanged: _onBusinessChanged,
                setupSteps: _navPhase == PartnerNavPhase.onboarding &&
                        PartnerMenuAccess(business.role).seesSetupGuide
                    ? _setupSteps
                    : const [],
                onOpenSetupTarget: _openSetupTarget,
                onShowAllTabs: _navPhase == PartnerNavPhase.onboarding
                    ? () => unawaited(_unlockFullNav(announce: true))
                    : null,
                onSetupChanged: () => unawaited(_checkOnboarding()),
              ),
          },
    ];
    final stack = CustomScrollView(
      controller: _pages,
      scrollDirection: Axis.horizontal,
      physics: const PageScrollPhysics(),
      scrollCacheExtent: ScrollCacheExtent.viewport(tabs.length.toDouble()),
      slivers: [
        SliverFillViewport(
          // Clé par onglet : quand des onglets s'insèrent (fin de la mise en route),
          // chaque page garde son état au lieu de le céder à sa voisine
          delegate: SliverChildListDelegate([
            for (var i = 0; i < pages.length; i++) _KeepAlivePage(key: ValueKey(tabs[i]), child: pages[i]),
          ]),
        ),
      ],
    );
    final days = _subscription?.daysRemaining();
    if (days == null || days > 3) return stack;
    return Column(
      children: [
        _SubscriptionEndingBanner(
          days: days,
          trial: _subscriptionStatus == SubscriptionStatus.trial,
          isOwner: business.role == 'owner',
        ),
        Expanded(child: stack),
      ],
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return ErrorView(
        message: _error!,
        onRetry: _business == null ? _loadBusinesses : () => _selectBusiness(_business!),
      );
    }
    if (_hasNoBusiness) {
      return _CreateBoutique(
        initialName: _pendingName,
        initialKind: _pendingKind,
        busy: _creating,
        error: _createError,
        onCreate: _createBoutique,
      );
    }
    if (_businesses.isEmpty) {
      // Même déconnexion que le menu : confirmation, puis « Déconnexion… »
      return _NoAccess(email: widget.session.user?.email, onSignOut: _signOut);
    }
    if (_blocked && _business != null) {
      return _SubscriptionExpired(
        business: _business!,
        subscription: _subscription,
        checking: _checkingSubscription,
        onCheck: () => _checkSubscription(manual: true),
        onOpenOrders: _business!.sellsProducts ? () => _openRemainingOrders(_business!) : null,
        onSwitchBusiness: _businesses.length > 1 ? _chooseBusiness : null,
      );
    }

    final theme = Theme.of(context);
    final products = _visible;
    final onlineCount = _products.where((p) => p.isActive).length;
    final hiddenCount = _products.length - onlineCount;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // « À la une » à partager en statut (migration 260) : liste en ligne, sans recherche
          if (_visibility == _Visibility.online && _search.trim().isEmpty && onlineCount > 0)
            SliverToBoxAdapter(
              child: DailyPickCard(
                key: ValueKey('daily-pick-${_business!.id}'),
                repository: _repository,
                business: _business!,
                products: _products,
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => _search = v),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Rechercher un produit',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SegmentedButton<_Visibility>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: _Visibility.online, label: Text('En ligne ($onlineCount)')),
                  ButtonSegment(value: _Visibility.hidden, label: Text('Masqués ($hiddenCount)')),
                ],
                selected: {_visibility},
                onSelectionChanged: (s) => setState(() => _visibility = s.first),
              ),
            ),
          ),
          if (products.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 96),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.inventory_2_outlined, size: 40, color: theme.colorScheme.outline),
                    const SizedBox(height: 12),
                    Text(
                      _emptyMessage(),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 96),
              sliver: SliverList.separated(
                itemCount: products.length,
                separatorBuilder: (_, __) => const Divider(indent: 88),
                itemBuilder: (context, index) => _ProductRow(
                  product: products[index],
                  currency: _business!.currency,
                  onTap: () => _openForm(products[index]),
                  // Un produit masqué n'est pas visible en boutique : rien à partager
                  onShare: products[index].isActive
                      ? (shareContext) async {
                          final business = _business!;
                          final product = products[index];
                          // Noté pour la rotation de « À la une » (migration 260)
                          if (await shareProductOf(shareContext, business, product, source: ShareSource.partnerList)) {
                            unawaited(_repository.recordOfferShare(business.id, OfferKind.product, product.id));
                          }
                        }
                      : null,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _emptyMessage() {
    if (_search.trim().isNotEmpty) return 'Aucun produit ne correspond à « ${_search.trim()} ».';
    if (_visibility == _Visibility.hidden) return 'Aucun produit masqué. Tous vos produits sont visibles en boutique.';
    return 'Aucun produit en ligne.\nAjoutez votre premier produit pour qu’il apparaisse dans la boutique.';
  }
}

class _ProductRow extends StatelessWidget {
  const _ProductRow({required this.product, required this.currency, required this.onTap, this.onShare});

  final PartnerProduct product;
  final String currency;
  final VoidCallback onTap;

  /// Partage du produit (Statut WhatsApp, réseaux sociaux) — reçoit le contexte du bouton
  final void Function(BuildContext buttonContext)? onShare;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final String stockLabel;
    final Color stockColor;
    if (!product.trackStock) {
      stockLabel = 'Stock non suivi';
      stockColor = scheme.onSurfaceVariant;
    } else if (product.outOfStock) {
      stockLabel = 'Épuisé';
      stockColor = scheme.error;
    } else {
      stockLabel = '${product.stock} en stock';
      stockColor = scheme.onSurfaceVariant;
    }
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(dimension: 58, child: ProductImage(url: product.imageUrl)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    formatCurrency(product.price, currency),
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(stockLabel, style: theme.textTheme.bodySmall?.copyWith(color: stockColor)),
                ],
              ),
            ),
            if (onShare != null)
              Builder(
                builder: (buttonContext) => IconButton(
                  tooltip: 'Partager (WhatsApp, Statut…)',
                  icon: Icon(Icons.share_outlined, color: scheme.primary),
                  onPressed: () => onShare!(buttonContext),
                ),
              ),
            Icon(Icons.chevron_right_rounded, color: scheme.outline),
          ],
        ),
      ),
    );
  }
}

/// iOS : pas de lien vers un paiement hors App Store (règle 3.1.1) — on dit seulement
/// où renouveler. Android (APK hors Play Store) : lien direct vers /billing.
bool get _canLinkToBilling => defaultTargetPlatform != TargetPlatform.iOS;

Future<void> _openBilling() =>
    launchUrl(Uri.parse('${AppConfig.siteUrl}/billing'), mode: LaunchMode.externalApplication);

/// Fin de l'essai ou de l'abonnement dans 3 jours ou moins.
class _SubscriptionEndingBanner extends StatelessWidget {
  const _SubscriptionEndingBanner({required this.days, required this.trial, required this.isOwner});

  final int days;
  final bool trial;
  final bool isOwner;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final what = trial ? 'Votre essai gratuit' : 'Votre abonnement';
    final when = switch (days) {
      <= 0 => 'se termine aujourd’hui',
      1 => 'se termine demain',
      _ => 'se termine dans $days jours',
    };
    final canRenew = isOwner && _canLinkToBilling;
    return Material(
      color: scheme.tertiaryContainer,
      child: InkWell(
        onTap: canRenew ? _openBilling : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            children: [
              Icon(Icons.schedule_rounded, color: scheme.onTertiaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$what $when.${isOwner ? '' : ' Prévenez le propriétaire.'}',
                  style: TextStyle(color: scheme.onTertiaryContainer, fontWeight: FontWeight.w600),
                ),
              ),
              if (canRenew) ...[
                const SizedBox(width: 8),
                Text(
                  'Renouveler',
                  style: TextStyle(color: scheme.onTertiaryContainer, fontWeight: FontWeight.w800),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Abonnement expiré ou absent : même blocage que le dashboard web.
class _SubscriptionExpired extends StatelessWidget {
  const _SubscriptionExpired({
    required this.business,
    required this.subscription,
    required this.checking,
    required this.onCheck,
    required this.onOpenOrders,
    required this.onSwitchBusiness,
  });

  final PartnerBusiness business;
  final PartnerSubscription? subscription;
  final bool checking;
  final VoidCallback onCheck;

  /// Commandes déjà passées : elles se terminent même sans abonnement
  final VoidCallback? onOpenOrders;
  final VoidCallback? onSwitchBusiness;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isOwner = business.role == 'owner';
    final sub = subscription;
    final end = sub?.endsAt?.toLocal();
    final title = sub == null
        ? 'Aucun abonnement actif'
        : sub.status == 'trial'
            ? 'Votre essai gratuit est terminé'
            : 'Votre abonnement a expiré';
    String two(int v) => v.toString().padLeft(2, '0');
    final since = end == null ? '' : ' le ${two(end.day)}/${two(end.month)}/${end.year}';
    final ended = 'L’abonnement ELM de « ${business.name} » a pris fin$since.';
    final next = !isOwner
        ? 'Demandez au propriétaire de le renouveler pour continuer à gérer la boutique.'
        : _canLinkToBilling
            ? 'Renouvelez-le pour continuer à gérer vos produits, commandes et travaux.'
            : 'Renouvelez-le depuis votre espace ELM sur ordinateur, puis revenez ici.';
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_clock_outlined, size: 44, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '$ended $next',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            if (isOwner && _canLinkToBilling) ...[
              FilledButton.icon(
                onPressed: _openBilling,
                icon: const Icon(Icons.open_in_new_rounded),
                label: const Text('Renouveler l’abonnement'),
              ),
              const SizedBox(height: 8),
            ],
            OutlinedButton.icon(
              onPressed: checking ? null : onCheck,
              icon: checking
                  ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh_rounded),
              label: const Text('J’ai renouvelé, vérifier'),
            ),
            if (onOpenOrders != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: onOpenOrders,
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('Terminer mes commandes en cours'),
              ),
            ],
            const SizedBox(height: 8),
            TextButton(onPressed: () => showContactSheet(context), child: const Text('Nous contacter')),
            if (onSwitchBusiness != null)
              TextButton(onPressed: onSwitchBusiness, child: const Text('Changer de boutique')),
          ],
        ),
      ),
    );
  }
}

/// Compte connecté sans rôle propriétaire / admin / manager sur aucune boutique.
/// Livreur connecté par numéro, premier passage : le nom que verront ses clients
/// et les boutiques (« Awa D. »)
class _LivreurNameForm extends StatefulWidget {
  const _LivreurNameForm({required this.busy, required this.error, required this.onSubmit, required this.onSignOut});

  final bool busy;
  final String? error;
  final Future<void> Function(String name) onSubmit;
  final Future<void> Function() onSignOut;

  @override
  State<_LivreurNameForm> createState() => _LivreurNameFormState();
}

class _LivreurNameFormState extends State<_LivreurNameForm> {
  final _name = TextEditingController();
  String? _invalid;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.length < 2) {
      setState(() => _invalid = 'Indiquez votre prénom et votre nom, ex. Awa Diop.');
      return;
    }
    setState(() => _invalid = null);
    widget.onSubmit(name);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Votre compte livreur')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
          children: [
            Text('Comment vous appelez-vous ?', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              'Vos clients et les boutiques voient votre prénom et l’initiale de votre nom. '
              'Vous recevez ensuite votre code livreur à leur donner.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              autofillHints: const [AutofillHints.name],
              autofocus: true,
              onSubmitted: (_) => widget.busy ? null : _submit(),
              decoration: InputDecoration(labelText: 'Prénom et nom', hintText: 'Ex : Awa Diop', errorText: _invalid),
            ),
            if (widget.error != null) ...[
              const SizedBox(height: 14),
              Text(widget.error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: widget.busy ? null : _submit,
              child: widget.busy
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Créer mon compte livreur'),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: widget.busy ? null : widget.onSignOut, child: const Text('Annuler')),
          ],
        ),
      ),
    );
  }
}

class _NoAccess extends StatelessWidget {
  const _NoAccess({required this.email, required this.onSignOut});

  final String? email;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline_rounded, size: 40, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              'Ce compte ne peut pas gérer de produits',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              '${email ?? 'Ce compte'} n’est propriétaire, administrateur ou manager d’aucune boutique. '
              'Demandez au propriétaire de vous donner le rôle manager dans ELM.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: onSignOut,
              child: const Text('Se connecter avec un autre compte'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compte sans boutique : dernière étape de l'inscription.
class _CreateBoutique extends StatefulWidget {
  const _CreateBoutique({
    required this.initialName,
    required this.initialKind,
    required this.busy,
    required this.error,
    required this.onCreate,
  });

  final String initialName;
  final BusinessKind initialKind;
  final bool busy;
  final String? error;
  final void Function(String name, BusinessKind kind) onCreate;

  @override
  State<_CreateBoutique> createState() => _CreateBoutiqueState();
}

class _CreateBoutiqueState extends State<_CreateBoutique> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  late BusinessKind _kind = widget.initialKind;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
        children: [
          Text('Créez votre boutique', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'Votre compte est prêt. Choisissez votre activité et le nom que les clients '
            'verront dans l’app.',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          BusinessKindPicker(value: _kind, onChanged: (k) => setState(() => _kind = k)),
          const SizedBox(height: 20),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: _kind == BusinessKind.services ? 'Nom de l’établissement' : 'Nom de la boutique',
              hintText: _kind == BusinessKind.services ? 'Ex : Garage Diop Auto' : 'Ex : Boutique Ndèye Mode',
            ),
            validator: (v) =>
                (v ?? '').trim().length < 2 ? 'Donnez le nom affiché aux clients (2 caractères minimum).' : null,
          ),
          if (widget.error != null) ...[
            const SizedBox(height: 14),
            Text(widget.error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: widget.busy
                ? null
                : () {
                    if (_formKey.currentState!.validate()) widget.onCreate(_name.text.trim(), _kind);
                  },
            child: widget.busy
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : const Text('Créer ma boutique'),
          ),
        ],
      ),
    );
  }
}

/// Garde une page des onglets du bas en mémoire (liste, position de défilement)
/// quand elle sort de l'écran.
class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({super.key, required this.child});

  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
