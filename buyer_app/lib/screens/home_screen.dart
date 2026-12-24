import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/boutique_repository.dart';
import '../data/local_store.dart';
import '../models/delivery_point.dart';
import '../models/directory.dart';
import '../models/my_space_summary.dart';
import '../models/review.dart' show formatRating;
import '../partner/partner_screen.dart';
import '../partner/partner_session.dart';
import '../services/analytics.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/client_drawer.dart';
import '../widgets/contact_sheet.dart';
import '../widgets/moderation.dart';
import '../services/location_service.dart';
import '../services/push_service.dart';
import 'notifications_screen.dart';
import '../services/update_service.dart';
import '../theme.dart';
import 'blocked_screen.dart';
import 'boutique_screen.dart';
import 'client_account_screen.dart';
import 'my_tracking_screen.dart';
import 'tracking_screen.dart';
import 'service_screen.dart';
import 'terms_screen.dart';

/// Accueil : annuaire des boutiques et services ELM avec recherche,
/// fiches récemment visitées, ouverture par lien partagé.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.repository, required this.store});

  final BoutiqueRepository repository;
  final LocalStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  final _searchController = TextEditingController();

  /// Onglets Tout / Restaurants / Boutiques / Services : une page par onglet (TabBarView), qui suit
  /// le doigt au balayage
  late final TabController _tabs = TabController(length: DirectoryKind.values.length, vsync: this)
    ..addListener(() {
      if (_tabs.index != _activeTab) setState(() => _activeTab = _tabs.index);
    });

  /// Onglet affiché : seul lui relance sa recherche quand [_query] change, les autres
  /// le font quand on y revient (une requête par recherche, pas une par onglet ouvert)
  int _activeTab = 0;
  Timer? _debounce;

  String _query = '';

  List<RecentBoutique> _recents = [];

  /// Favoris (cœur sur une boutique), en tête de l'accueil
  List<RecentBoutique> _favorites = [];

  /// Boutiques bloquées sur ce téléphone : masquées de l'annuaire et des récents
  Set<String> _blockedIds = {};

  /// Récentes / favorites sorties de l'annuaire (LocalStore.visitKey) : masquées
  /// tant qu'elles n'y sont pas revenues (directory_visibility, migration 237)
  Set<String> _hiddenVisits = {};

  /// « Près de moi » : position approximative qui trie l'annuaire ; null = éteint
  DeliveryPoint? _near;
  bool _locating = false;

  /// Liens https://www.elm-app.click/boutique|services/… (QR codes, WhatsApp) :
  /// le flux émet aussi le lien qui a lancé l'app.
  StreamSubscription<Uri>? _linkSubscription;

  @override
  void initState() {
    super.initState();
    PartnerSession.livreurOnly.addListener(_onPartnerHome);
    PartnerSession.teamHome.addListener(_onPartnerHome);
    PartnerSession.partnerBrowsing.addListener(_onPartnerBrowsing);
    _loadRecents();
    _loadBlocked();
    _restoreNear();
    _loadPartnerTeam();
    sendPendingBlockReports(widget.repository, widget.store);
    _linkSubscription = AppLinks().uriLinkStream.listen(_handleIncomingLink);
    // Toucher d'une notification de suivi → écran de suivi
    PushService.instance.onOpenLink = _handleIncomingLink;
    // Android (APK hors Play Store) : nouvelle version publiée ? Au lancement, puis à
    // chaque retour dans l'app (une app rarement fermée voit aussi les mises à jour)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) UpdateService.checkForUpdate(context);
    });
    _updateLifecycle = AppLifecycleListener(onResume: () {
      if (mounted) UpdateService.checkForUpdate(context);
      unawaited(_loadMySpace());
    });
    unawaited(_loadMySpace());
  }

  /// Commandes et services en cours sur ce téléphone : nombre sur « Mon espace »
  MySpaceSummary _mySpace = MySpaceSummary.empty;

  Future<void> _loadMySpace() async {
    try {
      final summary = await MySpaceSummary.load(widget.store);
      if (mounted) setState(() => _mySpace = summary);
    } catch (_) {
      // Lecture locale ratée : pas de nombre, rien d'autre ne change
    }
  }

  AppLifecycleListener? _updateLifecycle;

  /// Téléphone d'une boutique (équipe connectée, pas un simple livreur) : l'en-tête
  /// propose « Ma boutique » en un toucher, sans passer par le menu
  bool _partnerTeam = false;

  Future<void> _loadPartnerTeam() async {
    final team = await PartnerSession.blocksClientAccount();
    if (mounted && team != _partnerTeam) setState(() => _partnerTeam = team);
  }

  /// Espace partenaire, puis relecture au retour (connexion / déconnexion faite dedans)
  Future<void> _openPartner() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PartnerScreen()));
    await _loadPartnerTeam();
  }

  /// Alerte touchée quand l'espace partenaire est l'accueil : il est recréé sur
  /// l'alerte (bonne boutique, bon onglet), sans second espace par-dessus
  PartnerAlert? _homeAlert;

  /// Livreur connecté ou déconnecté (ou session partenaire oubliée) : l'accueil
  /// change, rien ne reste ouvert par-dessus
  void _onPartnerHome() {
    if (!mounted) return;
    setState(() => _homeAlert = null);
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  /// Annuaire ouvert depuis l'espace partenaire, ou retour à celui-ci
  void _onPartnerBrowsing() {
    if (mounted) setState(() {});
  }

  /// Dans l'annuaire : retour à l'espace partenaire (« Mes livraisons » ou la
  /// boutique), rien ne reste ouvert
  void _backToPartnerHome() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    PartnerSession.partnerBrowsing.value = false;
  }

  @override
  void dispose() {
    PartnerSession.livreurOnly.removeListener(_onPartnerHome);
    PartnerSession.teamHome.removeListener(_onPartnerHome);
    PartnerSession.partnerBrowsing.removeListener(_onPartnerBrowsing);
    _updateLifecycle?.dispose();
    _linkSubscription?.cancel();
    _debounce?.cancel();
    _searchController.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadRecents() async {
    final recents = await widget.store.recentBoutiques();
    final favorites = await widget.store.favorites();
    final hidden = await widget.store.hiddenVisits();
    if (mounted) {
      setState(() {
        _recents = recents;
        _favorites = favorites;
        _hiddenVisits = hidden;
      });
    }
    unawaited(_checkVisibility([...recents, ...favorites]));
  }

  /// Récentes et favorites encore dans l'annuaire ? Masque celles qui n'y sont plus,
  /// oublie les établissements supprimés. Hors ligne : rien ne change.
  Future<void> _checkVisibility(List<RecentBoutique> visits) async {
    if (visits.isEmpty) return;
    final ids = {for (final v in visits) v.id};
    final states = await widget.repository.directoryVisibility(ids);
    if (states == null) return;
    final deleted = ids.where((id) => isUuid(id) && !states.containsKey(id)).toSet();
    final hidden = {
      for (final v in visits)
        if (states[v.id] case final state? when !state.shows(v.kind)) LocalStore.visitKey(v.id, v.kind),
    };
    await widget.store.saveHiddenVisits(hidden);
    await widget.store.forgetBusinesses(deleted);
    final recents = await widget.store.recentBoutiques();
    final favorites = await widget.store.favorites();
    if (!mounted) return;
    setState(() {
      _recents = recents;
      _favorites = favorites;
      _hiddenVisits = hidden;
    });
  }

  /// Choix gardé d'une ouverture à l'autre, seulement si la position se lit sans
  /// rien demander : jamais de demande d'autorisation au lancement
  Future<void> _restoreNear() async {
    if (!await widget.store.nearMe()) return;
    await _refreshNear();
  }

  Future<void> _refreshNear() async {
    try {
      if (!await LocationService.isReady()) return;
      final point = await LocationService.nearbyPosition();
      // Éteint pendant la mesure : ne pas le rallumer
      if (mounted && await widget.store.nearMe() && mounted) setState(() => _near = point);
    } catch (_) {
      // Annuaire habituel, ou dernière position de cette ouverture
    }
  }

  Future<void> _toggleNear() async {
    if (_locating) return;
    if (_near != null) {
      setState(() => _near = null);
      await widget.store.setNearMe(false);
      return;
    }
    setState(() => _locating = true);
    try {
      final point = await LocationService.nearbyPosition();
      await widget.store.setNearMe(true);
      if (mounted) setState(() => _near = point);
    } on LocationProblem catch (problem) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(problem.message),
          action: problem.settings == LocationSettingsTarget.none
              ? null
              : SnackBarAction(
                  label: 'Réglages',
                  onPressed: () => LocationService.openSettings(problem.settings),
                ),
        ));
    } catch (_) {
      if (mounted) _showMessage('Position introuvable pour le moment. Réessayez.');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _loadBlocked() async {
    final blocked = await widget.store.blockedBusinesses();
    if (mounted) setState(() => _blockedIds = {for (final b in blocked) b.id});
  }

  bool _isFavorite(RecentBoutique visit) => _favorites.any((f) => f.id == visit.id && f.kind == visit.kind);

  /// Bloquée sur ce téléphone, ou sortie de l'annuaire
  bool _isHidden(RecentBoutique visit) =>
      _blockedIds.contains(visit.id) || _hiddenVisits.contains(LocalStore.visitKey(visit.id, visit.kind));

  /// Récents sans les favoris : déjà affichés juste au-dessus
  List<RecentBoutique> get _visibleRecents =>
      _recents.where((r) => !_isHidden(r) && !_isFavorite(r)).toList();

  List<RecentBoutique> get _visibleFavorites =>
      _favorites.where((f) => !_isHidden(f)).toList();

  /// L'onglet affiché relance sa recherche quand [_query] change (didUpdateWidget)
  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (value.trim() == _query || !mounted) return;
      setState(() => _query = value.trim());
    });
  }

  /// [itemId] : lien direct partagé (produit ou prestation), sa fiche s'ouvre une fois
  /// le catalogue chargé
  Future<void> _open(String businessId, VisitKind kind, {String? itemId}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => kind == VisitKind.service
            ? ServiceScreen(
                businessId: businessId,
                repository: widget.repository,
                store: widget.store,
                openServiceId: itemId,
              )
            : BoutiqueScreen(
                boutiqueId: businessId,
                repository: widget.repository,
                store: widget.store,
                openProductId: itemId,
              ),
      ),
    );
    // Un blocage depuis la fiche la retire aussitôt de l'annuaire
    await _loadBlocked();
    await _loadRecents();
    // Commande passée ou demande envoyée depuis la fiche : « Mon espace » le compte
    await _loadMySpace();
  }

  Future<void> _openBlocked() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BlockedScreen(store: widget.store)),
    );
    await _loadBlocked();
  }

  void _push(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  void _openClientAccount({bool signOut = false}) => _push(
        ClientAccountScreen(store: widget.store, repository: widget.repository, signOutOnOpen: signOut),
      );

  Widget _buildDrawer() => ClientDrawer(
        onOpenTracking: _openMyTracking,
        mySpaceCount: _mySpace.openOrders + _mySpace.openServices,
        onOpenLink: _openLinkSheet,
        onOpenAccount: _openClientAccount,
        onOpenPartner: () => PartnerSession.partnerHome ? _backToPartnerHome() : unawaited(_openPartner()),
        onNotifications: () => _push(const NotificationsScreen()),
        onBlocked: _openBlocked,
        onContact: () => showContactSheet(context),
        onTerms: () => _push(const TermsScreen()),
        onSignOut: () => _openClientAccount(signOut: true),
      );

  Future<void> _openMyTracking() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MyTrackingScreen(repository: widget.repository, store: widget.store),
      ),
    );
    await _loadMySpace();
  }

  String? _lastLink;
  DateTime? _lastLinkAt;

  /// Attend que l'app soit au premier plan et qu'une image soit dessinée : sur iOS,
  /// le toucher d'une notification arrive avant le retour au premier plan, et une
  /// transition lancée à ce moment pouvait rester figée (accueil décalé, moitié noire).
  Future<void> _whenForeground() async {
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      });
      await resumed.future.timeout(const Duration(seconds: 3), onTimeout: () {});
      listener.dispose();
    }
    await binding.endOfFrame;
  }

  Future<void> _handleIncomingLink(Uri uri) async {
    // Même lien reçu deux fois de suite (notification signalée en double, lien
    // universel + notification) : une seule ouverture
    final key = uri.toString();
    final now = DateTime.now();
    if (key == _lastLink && _lastLinkAt != null && now.difference(_lastLinkAt!) < const Duration(seconds: 3)) return;
    _lastLink = key;
    _lastLinkAt = now;

    await _whenForeground();
    if (!mounted) return;

    // Lien de suivi (/track/<jeton>) : WhatsApp, QR code ou notification.
    // Une seule opération de navigation (pas de popUntil puis push qui s'animent
    // en même temps) : l'écran de suivi remplace tout ce qui était ouvert.
    // Alerte boutique (/partenaire/commandes, /atelier, /rendez-vous, /livraisons) :
    // espace partenaire sur l'onglet concerné
    final partnerAlert = PartnerAlert.fromUri(uri);
    if (partnerAlert != null) {
      if (PartnerSession.partnerHome) {
        PartnerSession.partnerBrowsing.value = false;
        setState(() => _homeAlert = partnerAlert);
        Navigator.of(context).popUntil((route) => route.isFirst);
        return;
      }
      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => PartnerScreen(alert: partnerAlert),
        ),
        (route) => route.isFirst,
      );
      await _loadPartnerTeam();
      return;
    }
    // Alerte de sécurité du compte (/mon-compte, migration 201) : « Mon code
    // client », où s'affiche « Ce n'est pas moi »
    if (uri.path.startsWith('/mon-compte')) {
      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => ClientAccountScreen(store: widget.store, repository: widget.repository),
        ),
        (route) => route.isFirst,
      );
      return;
    }
    // Notification d'une commande (/mon-espace/commandes) : « Mon espace › Commandes »
    if (uri.path.startsWith('/mon-espace')) {
      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => MyTrackingScreen(
            repository: widget.repository,
            store: widget.store,
            initialTab: uri.path.contains('services') ? MySpaceTab.services : MySpaceTab.orders,
            openOrderRef: uri.queryParameters['commande'],
            openAppointmentToken: uri.queryParameters['rdv'],
          ),
        ),
        (route) => route.isFirst,
      );
      await _loadMySpace();
      return;
    }
    final trackingToken = parseTrackingToken(key);
    if (trackingToken != null) {
      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => TrackingScreen(token: trackingToken, repository: widget.repository, store: widget.store),
        ),
        (route) => route.isFirst,
      );
      await _loadMySpace();
      return;
    }
    final target = parseBusinessLink(key);
    if (target == null || !mounted) return;
    try {
      final info = await widget.repository.findBoutique(target.ref);
      if (!mounted) return;
      if (info == null) {
        _showMessage('Ce lien de boutique n’est plus valide.');
        return;
      }
      // Fiche liée ouverte depuis l'accueil, quel que soit l'écran affiché
      Navigator.of(context).popUntil((route) => route.isFirst);
      await _open(info.id, target.kind, itemId: target.itemId);
    } catch (_) {
      if (mounted) _showMessage('Impossible d’ouvrir ce lien. Vérifiez votre connexion.');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openEntry(DirectoryEntry entry) async {
    if (entry.hasProducts && entry.hasServices) {
      final kind = await showModalBottomSheet<VisitKind>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(entry.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Que souhaitez-vous faire ?'),
              ),
              ListTile(
                leading: const Icon(Icons.shopping_bag_outlined),
                title: const Text('Voir les produits'),
                subtitle: const Text('Commander en retrait ou en livraison'),
                onTap: () => Navigator.of(context).pop(VisitKind.boutique),
              ),
              ListTile(
                leading: const Icon(Icons.build_outlined),
                title: const Text('Demander un service'),
                subtitle: const Text('Choisir des prestations et être recontacté'),
                onTap: () => Navigator.of(context).pop(VisitKind.service),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (kind != null && mounted) await _open(entry.id, kind);
      return;
    }
    await _open(entry.id, entry.hasProducts ? VisitKind.boutique : VisitKind.service);
  }

  /// Appui long sur un favori : retiré, avec « Annuler »
  Future<void> _unfavorite(RecentBoutique favorite) async {
    final index = _favorites.indexWhere((f) => f.id == favorite.id && f.kind == favorite.kind);
    final next = await widget.store.removeFavorite(favorite.id, favorite.kind);
    if (!mounted) return;
    setState(() => _favorites = next);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${favorite.name} retirée de vos favoris'),
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () async {
            final restored = await widget.store.restoreFavorite(favorite, index < 0 ? 0 : index);
            if (mounted) setState(() => _favorites = restored);
          },
        ),
      ));
  }

  Future<void> _forget(RecentBoutique visit) async {
    final next = await widget.store.forgetBoutique(visit);
    if (!mounted) return;
    setState(() => _recents = next);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('${visit.name} retirée de la liste')));
  }

  Future<void> _openLinkSheet() async {
    final target = await showModalBottomSheet<_ResolvedLink>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _OpenLinkSheet(repository: widget.repository),
    );
    if (target != null && mounted) await _open(target.businessId, target.kind, itemId: target.itemId);
  }

  @override
  Widget build(BuildContext context) {
    // Livreur : « Mes livraisons » est l'accueil. Cet écran reste dessous pour les liens,
    // les notifications et les mises à jour.
    final partnerHome = PartnerSession.partnerHome;
    final browsing = partnerHome && PartnerSession.partnerBrowsing.value;
    if (partnerHome && !browsing) {
      return PartnerScreen(key: ObjectKey(_homeAlert), alert: _homeAlert);
    }
    Analytics.screenOf(context, AnalyticsScreen.directory);
    final theme = Theme.of(context);
    final topInset = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Icônes de la barre d'état en clair sur le bandeau marine
      value: SystemUiOverlayStyle.light,
      child: PopScope(
        // Annuaire ouvert depuis l'espace partenaire : retour arrière = cet espace
        canPop: !browsing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && browsing) _backToPartnerHome();
        },
        child: Scaffold(
        drawer: _buildDrawer(),
        // Livreur : bouton de retour flottant ; équipe d'une boutique : « Ma boutique »
        // de l'en-tête suffit
        floatingActionButton: browsing && PartnerSession.livreurOnly.value
            ? FloatingActionButton.extended(
                onPressed: _backToPartnerHome,
                icon: const Icon(Icons.delivery_dining_outlined),
                label: const Text('Mes livraisons'),
              )
            : null,
        body: Column(
          children: [
            // Bande marine sous la barre d'état, toujours visible au défilement
            Container(height: topInset, color: _bandColor(theme)),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: NestedScrollView(
                  headerSliverBuilder: (context, _) => [
                    SliverToBoxAdapter(
                      child: _HomeHeader(
                        searchController: _searchController,
                        onSearchChanged: _onSearchChanged,
                        onOpenTracking: _openMyTracking,
                        mySpaceCount: _mySpace.openOrders + _mySpace.openServices,
                        onOpenPartner: !_partnerTeam
                            ? null
                            : browsing
                                ? _backToPartnerHome
                                : () => unawaited(_openPartner()),
                      ),
                    ),
                    // Onglets épinglés : l'absorbeur indique aux pages la hauteur masquée
                    SliverOverlapAbsorber(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                      sliver: SliverPersistentHeader(
                        pinned: true,
                        delegate: _KindTabsDelegate(controller: _tabs, background: theme.colorScheme.surface),
                      ),
                    ),
                  ],
                  body: TabBarView(
                    controller: _tabs,
                    children: [
                      for (final kind in DirectoryKind.values)
                        _DirectoryPage(
                          key: PageStorageKey<DirectoryKind>(kind),
                          kind: kind,
                          active: kind.index == _activeTab,
                          query: _query,
                          repository: widget.repository,
                          store: widget.store,
                          blockedIds: _blockedIds,
                          recents: _query.isEmpty ? _visibleRecents : const [],
                          favorites: _query.isEmpty ? _visibleFavorites : const [],
                          onUnfavorite: _unfavorite,
                          near: _near,
                          locating: _locating,
                          onToggleNear: _toggleNear,
                          onRefreshRecents: () async {
                            await _loadRecents();
                            if (_near != null) await _refreshNear();
                          },
                          onOpenRecent: (visit) => _open(visit.id, visit.kind),
                          onForgetRecent: _forget,
                          onOpenEntry: _openEntry,
                          onBlocked: _loadBlocked,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Une page de l'annuaire (un onglet) : chargement, pagination et position de défilement
/// propres, gardés en mémoire quand on passe à un autre onglet.
class _DirectoryPage extends StatefulWidget {
  const _DirectoryPage({
    super.key,
    required this.kind,
    required this.active,
    required this.query,
    required this.repository,
    required this.store,
    required this.blockedIds,
    required this.recents,
    required this.favorites,
    required this.onUnfavorite,
    required this.near,
    required this.locating,
    required this.onToggleNear,
    required this.onRefreshRecents,
    required this.onOpenRecent,
    required this.onForgetRecent,
    required this.onOpenEntry,
    required this.onBlocked,
  });

  final DirectoryKind kind;

  /// Onglet affiché : une recherche changée ailleurs est relancée quand il le devient
  final bool active;
  final String query;
  final BoutiqueRepository repository;
  final LocalStore store;
  final Set<String> blockedIds;
  final List<RecentBoutique> recents;
  final List<RecentBoutique> favorites;
  final ValueChanged<RecentBoutique> onUnfavorite;

  /// « Près de moi » : les plus proches de ce point d'abord
  final DeliveryPoint? near;
  final bool locating;
  final VoidCallback onToggleNear;
  final Future<void> Function() onRefreshRecents;
  final ValueChanged<RecentBoutique> onOpenRecent;
  final ValueChanged<RecentBoutique> onForgetRecent;
  final ValueChanged<DirectoryEntry> onOpenEntry;
  final Future<void> Function() onBlocked;

  @override
  State<_DirectoryPage> createState() => _DirectoryPageState();
}

class _DirectoryPageState extends State<_DirectoryPage> with AutomaticKeepAliveClientMixin {
  List<DirectoryEntry> _entries = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;

  /// Page suivante en échec : « Réessayer » en bas de liste (en bas, plus aucun
  /// défilement ne relançait le chargement)
  bool _loadMoreFailed = false;
  String? _error;
  // Ignore les réponses d'une recherche dépassée (frappe rapide)
  int _requestId = 0;

  /// Annuaire affiché depuis le téléphone (réseau indisponible) : date de cette version
  DateTime? _offlineSince;
  DateTime? _cachedAt;

  /// Recherche des résultats affichés (ou en cours de chargement)
  String? _loadedQuery;
  DeliveryPoint? _loadedNear;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant _DirectoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Onglet affiché dont la recherche a changé (frappe ici, ou faite sur un autre onglet)
    if (widget.active && (widget.query != _loadedQuery || widget.near != _loadedNear)) _reload();
  }

  List<DirectoryEntry> get _visibleEntries =>
      _entries.where((e) => !widget.blockedIds.contains(e.id)).toList();

  /// « Près de moi » sans aucune distance : le dire, plutôt qu'une liste qui semble triée.
  /// Les boutiques situées viennent en premier : la première suffit.
  bool get _noneLocated =>
      widget.near != null &&
      !_loading &&
      _offlineSince == null &&
      _entries.isNotEmpty &&
      _entries.first.distanceMeters == null;

  Future<void> _reload() async {
    final id = ++_requestId;
    _loadedQuery = widget.query;
    final near = _loadedNear = widget.near;
    final browsing = widget.query.trim().isEmpty;
    setState(() {
      _loading = true;
      _error = null;
      _loadMoreFailed = false;
      _offlineSince = null;
      _cachedAt = null;
    });
    // Sans recherche : la dernière liste vue s'affiche tout de suite (ouverture
    // instantanée, consultable hors ligne), le réseau la remplace ensuite
    if (browsing) {
      final cached = await widget.repository.cachedDirectory(widget.kind);
      if (id != _requestId || !mounted) return;
      if (cached != null && cached.value.isNotEmpty) {
        setState(() {
          _entries = cached.value;
          _cachedAt = cached.savedAt;
          _hasMore = false; // pas de page suivante tant que le réseau n'a pas répondu
          // « Près de moi » : la liste gardée n'est pas triée, elle ne sert que sans réseau
          _loading = near != null;
        });
      }
    }
    try {
      final page = await widget.repository.directory(search: widget.query, kind: widget.kind, near: near);
      if (id != _requestId || !mounted) return;
      setState(() {
        _entries = page;
        _hasMore = page.length == BoutiqueRepository.directoryPageSize;
        _cachedAt = null;
      });
    } catch (_) {
      if (id == _requestId && mounted) {
        if (_cachedAt != null) {
          setState(() => _offlineSince = _cachedAt);
        } else {
          setState(() => _error = 'Impossible de charger les boutiques. Vérifiez votre connexion.');
        }
      }
    } finally {
      if (id == _requestId && mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    final id = _requestId;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final page = await widget.repository.directory(
        search: widget.query,
        kind: widget.kind,
        offset: _entries.length,
        near: _loadedNear,
      );
      if (id != _requestId || !mounted) return;
      setState(() {
        _entries = [..._entries, ...page];
        _hasMore = page.length == BoutiqueRepository.directoryPageSize;
      });
    } catch (_) {
      if (id == _requestId && mounted) setState(() => _loadMoreFailed = true);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// Pagination : près du bas de la liste de cet onglet
  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) return false;
    if (_loading || _loadingMore || _loadMoreFailed || !_hasMore || _error != null) return false;
    if (notification.metrics.extentAfter < 400) _loadMore();
    return false;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: RefreshIndicator(
        onRefresh: () async {
          await widget.onRefreshRecents();
          await _reload();
        },
        child: CustomScrollView(
          key: PageStorageKey<String>('directory-${widget.kind.name}'),
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverOverlapInjector(handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context)),
            if (widget.favorites.isNotEmpty)
              SliverToBoxAdapter(
                child: _RecentStrip(
                  title: 'Vos favoris',
                  favorite: true,
                  recents: widget.favorites,
                  onOpen: widget.onOpenRecent,
                  onForget: widget.onUnfavorite,
                ),
              ),
            if (widget.recents.isNotEmpty)
              SliverToBoxAdapter(
                child: _RecentStrip(
                  title: 'Vos boutiques récentes',
                  recents: widget.recents,
                  onOpen: widget.onOpenRecent,
                  onForget: widget.onForgetRecent,
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionTitle(
                      widget.query.isNotEmpty
                          ? 'Résultats pour « ${widget.query} »'
                          : widget.near != null
                              ? 'Près de vous'
                              : widget.kind == DirectoryKind.restaurant
                                  ? 'Tous les restaurants'
                                  : 'Toutes les boutiques',
                      trailing: FilterChip(
                        avatar: widget.locating
                            ? const CircularProgressIndicator(strokeWidth: 2)
                            : const Icon(Icons.near_me_outlined),
                        showCheckmark: false,
                        label: const Text('Près de moi'),
                        selected: widget.near != null,
                        onSelected: widget.locating ? null : (_) => widget.onToggleNear(),
                      ),
                    ),
                    if (_noneLocated)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          'Aucune de ces boutiques n’a encore indiqué sa position sur la carte.',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ..._buildDirectory(),
          ],
        ),
      ),
    );
  }

  static const _gridPadding = EdgeInsets.fromLTRB(16, 12, 16, 0);

  /// 2 colonnes sur téléphone, plus sur tablette. Hauteur fixe qui suit la taille
  /// de texte choisie par l'utilisateur : la photo garde sa place, le texte aussi.
  SliverGridDelegate get _gridDelegate => SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 240,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        mainAxisExtent: _DirectoryTile.coverHeight + MediaQuery.textScalerOf(context).scale(_DirectoryTile.textHeight),
      );

  List<Widget> _buildDirectory() {
    if (_loading) {
      return [
        SliverPadding(
          padding: _gridPadding,
          sliver: SliverGrid.builder(
            gridDelegate: _gridDelegate,
            itemCount: 6,
            itemBuilder: (_, __) => const _DirectoryTileSkeleton(),
          ),
        ),
      ];
    }
    if (_error != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: ErrorView(message: _error!, onRetry: _reload),
        ),
      ];
    }
    final entries = _visibleEntries;
    if (entries.isEmpty) {
      final theme = Theme.of(context);
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 32, 32, 64),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.search_off_rounded, size: 40, color: theme.colorScheme.outline),
                const SizedBox(height: 12),
                Text(
                  widget.query.isEmpty
                      ? widget.kind == DirectoryKind.restaurant
                          ? 'Aucun restaurant en ligne pour le moment.'
                          : 'Aucune boutique en ligne pour le moment.'
                      : 'Rien ne correspond à « ${widget.query} ».',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  widget.query.isEmpty
                      ? 'Revenez bientôt, ou ouvrez le lien reçu d’une boutique.'
                      : 'Essayez un nom, une activité (coiffure, pièces auto…) ou un quartier.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    return [
      if (_offlineSince != null)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(_gridPadding.left, 4, _gridPadding.right, 8),
          sliver: SliverToBoxAdapter(
            child: OfflineBanner(savedAt: _offlineSince!, onRetry: _reload),
          ),
        ),
      SliverPadding(
        padding: _gridPadding,
        sliver: SliverGrid.builder(
          gridDelegate: _gridDelegate,
          itemCount: entries.length,
          itemBuilder: (context, index) => _DirectoryTile(
            entry: entries[index],
            onTap: () => widget.onOpenEntry(entries[index]),
            // Signaler / bloquer : appui long (la fiche de la boutique a aussi son menu ⋮)
            onLongPress: () => showModerationSheet(
              context,
              repository: widget.repository,
              store: widget.store,
              subject: ModerationSubject(
                businessId: entries[index].id,
                businessName: entries[index].name,
                logoUrl: entries[index].logoUrl,
              ),
              onBlocked: widget.onBlocked,
            ),
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: _loadingMore
                ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                : _loadMoreFailed
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'La suite de la liste n’a pas pu être chargée.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          TextButton.icon(
                            onPressed: _loadMore,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Réessayer'),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
          ),
        ),
      ),
    ];
  }
}

Color _bandColor(ThemeData theme) =>
    theme.brightness == Brightness.dark ? ElmColors.navyDeep : ElmColors.navy;

/// Bandeau marine de l'accueil : marque, actions et recherche.
class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.searchController,
    required this.onSearchChanged,
    required this.onOpenTracking,
    this.mySpaceCount = 0,
    this.onOpenPartner,
  });

  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onOpenTracking;

  /// Commandes et services en cours : nombre sur « Mon espace »
  final int mySpaceCount;

  /// Téléphone d'une boutique : « Ma boutique » remplace « Mon espace » (resté dans le menu)
  final VoidCallback? onOpenPartner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const onBand = Colors.white;
    return Container(
      color: _bandColor(theme),
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Menu latéral (compte, réglages, aide), comme dans l'espace partenaire
              IconButton(
                tooltip: 'Menu',
                color: onBand,
                icon: const Icon(Icons.menu_rounded),
                onPressed: () => Scaffold.of(context).openDrawer(),
              ),
              const SizedBox(width: 2),
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(9)),
                child: Image.asset('assets/logo.png', width: 28, height: 28),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  'ELM Boutique',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(color: onBand, fontWeight: FontWeight.w800),
                ),
              ),
              const Spacer(),
              // Commandes et services du client : le libellé dit ce que l'icône seule ne disait pas
              TextButton.icon(
                onPressed: onOpenPartner ?? onOpenTracking,
                style: TextButton.styleFrom(
                  foregroundColor: onBand,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: onOpenPartner != null
                    ? const Icon(Icons.storefront_outlined)
                    : Badge(
                        isLabelVisible: mySpaceCount > 0,
                        label: Text(mySpaceCount > 99 ? '99+' : '$mySpaceCount'),
                        child: const Icon(Icons.receipt_long_outlined),
                      ),
                label: Text(onOpenPartner != null ? 'Ma boutique' : 'Mon espace'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 12),
            child: TextField(
              controller: searchController,
              onChanged: onSearchChanged,
              textInputAction: TextInputAction.search,
              style: theme.textTheme.bodyLarge?.copyWith(color: ElmColors.ink),
              cursorColor: ElmColors.blue,
              decoration: InputDecoration(
                fillColor: Colors.white,
                hintText: 'Nom, service ou quartier',
                hintStyle: const TextStyle(color: ElmColors.inkMuted),
                prefixIcon: const Icon(Icons.search_rounded, color: ElmColors.inkMuted),
                focusedBorder: const OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(10)),
                  borderSide: BorderSide(color: ElmColors.sun, width: 2),
                ),
                suffixIcon: ListenableBuilder(
                  listenable: searchController,
                  builder: (context, _) => searchController.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'Effacer',
                          color: ElmColors.inkMuted,
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            searchController.clear();
                            onSearchChanged('');
                          },
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Onglets Tout / Restaurants / Boutiques / Services, épinglés sous la bande de statut. Vrai TabBar :
/// l'indicateur suit le doigt pendant le balayage du TabBarView.
class _KindTabsDelegate extends SliverPersistentHeaderDelegate {
  _KindTabsDelegate({required this.controller, required this.background});

  final TabController controller;
  final Color background;

  static const _barHeight = 52.0;

  @override
  double get minExtent => _barHeight;

  @override
  double get maxExtent => _barHeight;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final labelStyle = theme.textTheme.labelLarge?.copyWith(fontSize: 15);
    return Material(
      color: background,
      child: TabBar(
        controller: controller,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        labelPadding: const EdgeInsets.symmetric(horizontal: 12),
        indicatorSize: TabBarIndicatorSize.tab,
        indicatorColor: scheme.primary,
        indicatorWeight: 3,
        dividerColor: scheme.outlineVariant,
        labelColor: scheme.onSurface,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: labelStyle,
        unselectedLabelStyle: labelStyle,
        tabs: [
          for (final kind in DirectoryKind.values) Tab(height: _barHeight - 3, text: kind.label),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_KindTabsDelegate old) => old.controller != controller || old.background != background;
}

class _DirectoryTile extends StatelessWidget {
  const _DirectoryTile({required this.entry, required this.onTap, required this.onLongPress});

  static const coverHeight = 112.0;

  /// Hauteur du texte sous la photo à la taille de texte 1 (nom sur 2 lignes compris),
  /// mise à l'échelle par la grille selon la taille choisie par l'utilisateur
  static const textHeight = 132.0;

  final DirectoryEntry entry;
  final VoidCallback onTap;

  /// Signaler / bloquer
  final VoidCallback onLongPress;

  String get _offer => switch ((entry.hasProducts, entry.hasServices)) {
        _ when entry.isRestaurant => 'Restaurant',
        (true, true) => 'Produits et services',
        (false, true) => 'Services',
        _ => 'Produits',
      };

  IconData get _offerIcon => entry.isRestaurant
      ? Icons.restaurant_rounded
      : entry.hasServices && !entry.hasProducts
      ? Icons.handyman_outlined
      : Icons.shopping_bag_outlined;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cover = entry.coverUrl;
    final hasCover = cover != null && cover.isNotEmpty;
    // Sans catégorie connue (migration 180 pas encore appliquée), on dit au moins
    // s'il s'agit de produits ou de services
    final what = entry.highlights.isNotEmpty ? entry.highlights.join(' · ') : _offer;
    final place = [
      if (entry.distanceMeters != null) distanceLabel(entry.distanceMeters!),
      if ((entry.address ?? '').isNotEmpty)
        entry.address!
      else if (entry.distanceMeters == null)
        _offer,
    ].join(' · ');
    final rating = entry.ratingCount > 0 && entry.ratingAverage != null
        ? 'noté ${formatRating(entry.ratingAverage!)} sur 5, ${entry.ratingCount} avis'
        : null;
    final hours = entry.opening?.statusLabel;
    // Lecteur d'écran : une seule annonce pour la carte, au lieu de morceaux de texte
    return Semantics(
      button: true,
      label: [entry.name, what, if (hours != null) hours, place, if (rating != null) rating].where((t) => t.isNotEmpty).join(', '),
      onLongPressHint: 'Signaler ou bloquer',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: coverHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (hasCover)
                      ProductImage(url: cover)
                    else
                      ColoredBox(
                        color: scheme.secondaryContainer.withValues(alpha: 0.55),
                        child: Center(child: BoutiqueLogo(url: entry.logoUrl, size: 64)),
                      ),
                    if (hasCover)
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: BoutiqueLogo(url: entry.logoUrl, size: 36),
                      ),
                    // « Ouvert · ferme à 23 h » : pastille aussi, même hauteur de carte
                    if (hours != null)
                      Positioned(
                        left: 8,
                        right: 8,
                        top: 8,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              hours,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall
                                  ?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    // Note des avis vérifiés : pastille sur la photo (hauteur de carte inchangée)
                    if (entry.ratingCount > 0 && entry.ratingAverage != null)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.star_rounded, size: 14, color: Colors.amber.shade400),
                              const SizedBox(width: 3),
                              Text(
                                '${formatRating(entry.ratingAverage!)} (${entry.ratingCount})',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        what,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurface,
                          height: 1.3,
                        ),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Icon(
                            entry.distanceMeters == null ? _offerIcon : Icons.near_me_outlined,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              place,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DirectoryTileSkeleton extends StatelessWidget {
  const _DirectoryTileSkeleton();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.surfaceContainerHighest;
    Widget bar(double width, double height) => Container(
          width: width,
          height: height,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
        );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(height: _DirectoryTile.coverHeight, color: color),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(110, 13),
                const SizedBox(height: 8),
                bar(130, 10),
                const SizedBox(height: 6),
                bar(80, 10),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Rangée de logos : favoris ou boutiques récentes. Appui long : retirer de la rangée.
class _RecentStrip extends StatelessWidget {
  const _RecentStrip({
    required this.title,
    required this.recents,
    required this.onOpen,
    required this.onForget,
    this.favorite = false,
  });

  final String title;
  final List<RecentBoutique> recents;
  final ValueChanged<RecentBoutique> onOpen;
  final ValueChanged<RecentBoutique> onForget;

  /// Favoris : petit cœur sur le logo
  final bool favorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: SectionTitle(title),
        ),
        SizedBox(
          height: 108,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: recents.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final visit = recents[index];
              return SizedBox(
                width: 84,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => onOpen(visit),
                  onLongPress: () => onForget(visit),
                  child: Column(
                    children: [
                      const SizedBox(height: 4),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          BoutiqueLogo(url: visit.logoUrl, size: 60),
                          if (favorite)
                            Positioned(
                              right: -4,
                              bottom: -4,
                              child: Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.surface,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(Icons.favorite_rounded, size: 14, color: theme.colorScheme.error),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        visit.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ResolvedLink {
  const _ResolvedLink(this.businessId, this.kind, {this.itemId});

  final String businessId;
  final VisitKind kind;
  final String? itemId;
}

/// Ouvrir une boutique ou un service à partir du lien reçu (WhatsApp, SMS…).
class _OpenLinkSheet extends StatefulWidget {
  const _OpenLinkSheet({required this.repository});

  final BoutiqueRepository repository;

  @override
  State<_OpenLinkSheet> createState() => _OpenLinkSheetState();
}

class _OpenLinkSheetState extends State<_OpenLinkSheet> {
  final _controller = TextEditingController();
  bool _opening = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final target = parseBusinessLink(_controller.text);
    if (target == null) {
      setState(() => _error = 'Collez le lien complet reçu de la boutique, ou son code.');
      return;
    }
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final info = await widget.repository.findBoutique(target.ref);
      if (!mounted) return;
      if (info == null) {
        setState(() {
          _opening = false;
          _error = 'Aucune boutique ne correspond à ce lien. Vérifiez-le auprès de la boutique.';
        });
        return;
      }
      Navigator.of(context).pop(_ResolvedLink(info.id, target.kind, itemId: target.itemId));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _opening = false;
        _error = 'Connexion impossible. Vérifiez votre accès à internet et réessayez.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Ouvrir un lien', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Lien ou code de la boutique',
              hintText: 'elm-app.click/boutique/…',
              prefixIcon: const Icon(Icons.link),
              helperText: 'Le lien reçu par WhatsApp, SMS ou sur les réseaux sociaux.',
              helperMaxLines: 2,
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _opening ? null : _submit,
            child: _opening
                ? const SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : const Text('Ouvrir'),
          ),
        ],
      ),
    );
  }
}
