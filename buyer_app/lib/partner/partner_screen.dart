import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../screens/notifications_screen.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/contact_sheet.dart';
import 'account_deletion_screen.dart';
import 'orders_tab.dart';
import 'partner_login_screen.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_session.dart';
import 'partner_signup_screen.dart'
    show BusinessKind, BusinessKindPicker, pendingBusinessKindKey, pendingBusinessNameKey;
import 'product_form_screen.dart';
import 'scan_client_screen.dart';
import 'appointments_tab.dart';
import 'service_catalog_tab.dart';
import 'shop_settings_screen.dart';
import '../services/crash_reporting.dart';

/// Point d'entrée de l'espace partenaire : connexion, puis produits, commandes en
/// ligne et ordres de travail de la boutique choisie.
class PartnerScreen extends StatefulWidget {
  const PartnerScreen({super.key, this.openAppointmentsFor});

  /// Alerte « nouvelle demande de rendez-vous » : boutique à ouvrir sur Atelier › Rendez-vous
  final String? openAppointmentsFor;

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
          listenable: _session,
          builder: (context, _) => _session.isSignedIn
              ? _ProductsHome(
                  // Nouvelle instance à chaque compte : rien ne reste du précédent
                  key: ValueKey(_session.user?.id),
                  session: _session,
                  openAppointmentsFor: widget.openAppointmentsFor,
                )
              : PartnerLoginScreen(session: _session),
        );
      },
    );
  }
}

enum _Visibility { online, hidden }

enum _Tab { products, orders, workshop, catalog, shop }

class _ProductsHome extends StatefulWidget {
  const _ProductsHome({super.key, required this.session, this.openAppointmentsFor});

  final PartnerSession session;
  final String? openAppointmentsFor;

  @override
  State<_ProductsHome> createState() => _ProductsHomeState();
}

class _ProductsHomeState extends State<_ProductsHome> {
  static const _lastBusinessKey = 'partner_business_id';

  late final _repository = PartnerRepository(widget.session.client);

  List<PartnerBusiness> _businesses = [];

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
  _Tab _tab = _Tab.shop;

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
    if (tabs[index] != _tab) setState(() => _tab = tabs[index]);
  }

  /// Toucher d'un onglet de la barre : la page glisse jusqu'à lui
  Future<void> _goToTab(_Tab tab) async {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    setState(() => _tab = tab);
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

  /// Ce téléphone reçoit les alertes de la boutique choisie (nouvelle demande de
  /// rendez-vous). Permission demandée ici : l'espace partenaire est le bon moment.
  Future<void> _registerAlerts(PartnerBusiness business) async {
    if (!business.hasServices) return;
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
          enabledMessage: business != null && business.hasServices
              ? 'Ce téléphone sera prévenu de chaque nouvelle demande de rendez-vous.'
              : 'Ce téléphone peut recevoir les notifications d’ELM Boutique.',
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
  /// toujours en premier : c'est l'accueil de l'espace (ce que voient les clients).
  /// 5 au plus : la barre du bas reste lisible.
  List<_Tab> get _tabs {
    final b = _business;
    final shop = [
      if (b?.sellsProducts ?? true) ...[_Tab.products, _Tab.orders],
    ];
    final services = [
      if (b?.hasServices ?? false) ...[_Tab.workshop, _Tab.catalog],
    ];
    return [
      _Tab.shop,
      ...((b?.isServiceFirst ?? false) ? [...services, ...shop] : [...shop, ...services]),
    ];
  }

  @override
  void initState() {
    super.initState();
    CrashReporting.setPartnerMode(true);
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_checkSubscription()));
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

  Future<void> _loadBusinesses() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final all = await _repository.myBusinesses();
      final manageable = all.where((b) => b.canManageProducts).toList();
      final prefs = await SharedPreferences.getInstance();
      // Nom choisi à l'inscription : sur ce téléphone, sinon dans le compte (inscrit ici
      // puis email confirmé, ou première connexion sur un autre appareil)
      final meta = widget.session.client.auth.currentUser?.userMetadata ?? const {};
      final pendingName = prefs.getString(pendingBusinessNameKey) ?? (meta['business_name'] as String?)?.trim() ?? '';
      final pendingSector = prefs.getString(pendingBusinessKindKey) ?? meta['business_sector'] as String?;
      if (!mounted) return;
      setState(() {
        _businesses = manageable;
        _hasNoBusiness = all.isEmpty;
        _pendingName = pendingName;
        _pendingKind = BusinessKind.fromSector(pendingSector);
      });
      if (manageable.isEmpty) {
        setState(() => _loading = false);
        // Inscription faite dans l'app : l'établissement se crée tout seul à la première
        // connexion (une fois : en cas d'échec, le formulaire reste pour réessayer)
        if (all.isEmpty && pendingName.isNotEmpty && !_autoCreateTried) {
          _autoCreateTried = true;
          await _createBoutique(pendingName, _pendingKind);
        }
        return;
      }
      final lastId = widget.openAppointmentsFor ?? prefs.getString(_lastBusinessKey);
      final initial = manageable.firstWhere((b) => b.id == lastId, orElse: () => manageable.first);
      await _selectBusiness(initial);
      // Ouvert par une alerte de rendez-vous : directement l'onglet Atelier
      if (mounted && widget.openAppointmentsFor == initial.id && _tabs.contains(_Tab.workshop)) {
        setState(() {
          _tab = _Tab.workshop;
          _openAppointments = true;
        });
      }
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

  Future<void> _createBoutique(String name, BusinessKind kind) async {
    setState(() {
      _creating = true;
      _createError = null;
    });
    try {
      await _repository.createBusiness(name, sector: kind.sector);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(pendingBusinessNameKey);
      await prefs.remove(pendingBusinessKindKey);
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

  /// Code client montré au comptoir ou dicté au téléphone (migration 178) : lie
  /// l'app du client à la boutique
  Future<void> _openScanClient() async {
    final business = _business;
    if (business == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => ScanClientScreen(repository: _repository, business: business)),
    );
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
      // Autre boutique : on ouvre sur son accueil (Ma boutique)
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
      if (!mounted || !_isCurrent(business)) return;
      setState(() {
        _products = results[0] as List<PartnerProduct>;
        _categories = results[1] as List<PartnerCategory>;
        _applySubscription(results[2] as PartnerSubscription?);
      });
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
    if (confirmed == true) await widget.session.signOut();
  }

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
    final business = _business;
    return Scaffold(
      appBar: AppBar(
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
        actions: [
          if (_ready)
            IconButton(
              tooltip: 'Scanner un client',
              icon: const Icon(Icons.qr_code_scanner_rounded),
              onPressed: _openScanClient,
            ),
          PopupMenuButton<String>(
            onSelected: (value) => switch (value) {
              'logout' => _signOut(),
              'delete' => _openAccountDeletion(),
              'contact' => showContactSheet(context),
              'notifications' => _openNotifications(),
              _ => _chooseBusiness(),
            },
            itemBuilder: (_) => [
              if (_businesses.length > 1) const PopupMenuItem(value: 'switch', child: Text('Changer de boutique')),
              const PopupMenuItem(value: 'notifications', child: Text('Notifications')),
              const PopupMenuItem(value: 'contact', child: Text('Nous contacter')),
              const PopupMenuItem(value: 'logout', child: Text('Se déconnecter')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'delete', child: Text('Supprimer mon compte')),
            ],
          ),
        ],
      ),
      floatingActionButton: !_ready || _tab != _Tab.products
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
    return NavigationBar(
      selectedIndex: tabs.indexOf(_tab).clamp(0, tabs.length - 1),
      onDestinationSelected: (index) => _goToTab(tabs[index]),
      destinations: [
        for (final tab in tabs)
          switch (tab) {
            _Tab.products => const NavigationDestination(
                icon: Icon(Icons.inventory_2_outlined),
                selectedIcon: Icon(Icons.inventory_2_rounded),
                label: 'Produits',
              ),
            _Tab.orders => NavigationDestination(
                icon: Badge(
                  isLabelVisible: _ordersTodo > 0,
                  label: Text('$_ordersTodo'),
                  child: const Icon(Icons.receipt_long_outlined),
                ),
                selectedIcon: Badge(
                  isLabelVisible: _ordersTodo > 0,
                  label: Text('$_ordersTodo'),
                  child: const Icon(Icons.receipt_long_rounded),
                ),
                label: 'Commandes',
              ),
            _Tab.workshop => NavigationDestination(
                icon: Badge(
                  isLabelVisible: _appointmentsTodo > 0,
                  label: Text('$_appointmentsTodo'),
                  child: const Icon(Icons.handyman_outlined),
                ),
                selectedIcon: Badge(
                  isLabelVisible: _appointmentsTodo > 0,
                  label: Text('$_appointmentsTodo'),
                  child: const Icon(Icons.handyman_rounded),
                ),
                label: 'Atelier',
              ),
            _Tab.catalog => const NavigationDestination(
                icon: Icon(Icons.design_services_outlined),
                selectedIcon: Icon(Icons.design_services_rounded),
                label: 'Prestations',
              ),
            _Tab.shop => const NavigationDestination(
                icon: Icon(Icons.storefront_outlined),
                selectedIcon: Icon(Icons.storefront_rounded),
                label: 'Ma boutique',
              ),
          },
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
            _Tab.products => _buildBody(),
            _Tab.orders => PartnerOrdersTab(
                key: ValueKey('orders-${business.id}'),
                repository: _repository,
                business: business,
                onTodoCount: (count) {
                  if (mounted && count != _ordersTodo) setState(() => _ordersTodo = count);
                },
              ),
            _Tab.workshop => PartnerWorkshopTab(
                key: ValueKey('workshop-${business.id}'),
                repository: _repository,
                business: business,
                initialAppointments: _openAppointments,
                onPendingCount: (count) {
                  if (mounted && count != _appointmentsTodo) setState(() => _appointmentsTodo = count);
                },
              ),
            _Tab.catalog => PartnerServiceCatalogTab(
                key: ValueKey('catalog-${business.id}'),
                repository: _repository,
                business: business,
              ),
            _Tab.shop => ShopSettingsTab(
                key: ValueKey('shop-${business.id}'),
                repository: _repository,
                business: business,
                onBusinessChanged: _onBusinessChanged,
                onContact: () => showContactSheet(context),
                onNotifications: _openNotifications,
                onSignOut: _signOut,
                onDeleteAccount: _openAccountDeletion,
                onSwitchBusiness: _businesses.length > 1 ? _chooseBusiness : null,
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
          delegate: SliverChildListDelegate([for (final page in pages) _KeepAlivePage(child: page)]),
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
      return _NoAccess(email: widget.session.user?.email, onSignOut: widget.session.signOut);
    }
    if (_blocked && _business != null) {
      return _SubscriptionExpired(
        business: _business!,
        subscription: _subscription,
        checking: _checkingSubscription,
        onCheck: () => _checkSubscription(manual: true),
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
  const _ProductRow({required this.product, required this.currency, required this.onTap});

  final PartnerProduct product;
  final String currency;
  final VoidCallback onTap;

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
    required this.onSwitchBusiness,
  });

  final PartnerBusiness business;
  final PartnerSubscription? subscription;
  final bool checking;
  final VoidCallback onCheck;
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
            ? 'Renouvelez-le pour continuer à gérer vos produits, commandes et ordres de travail.'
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
            OutlinedButton(onPressed: onSignOut, child: const Text('Se connecter avec un autre compte')),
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
  const _KeepAlivePage({required this.child});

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
