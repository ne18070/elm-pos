import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException, PostgrestException;

import '../data/local_store.dart';
import '../services/analytics.dart';
import '../services/location_service.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import 'delivery_code_sheet.dart';
import 'delivery_departure.dart';
import 'delivery_failure.dart';
import 'handover_location.dart';
import '../widgets/contact_sheet.dart';
import '../widgets/common.dart';
import '../widgets/drawer_items.dart';
import '../widgets/update_banner.dart';
import 'livreur_cash.dart';
import 'livreur_search.dart';
import 'partner_alert_cleanup.dart';
import 'partner_drawer.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// Espace d'un compte au rôle « Livreur » (migration 204) : uniquement les
/// commandes que la boutique lui a attribuées.
/// « Démarrer la livraison » (le livreur part : En cours de livraison) → (paiement à la livraison)
/// Encaisser → Livrée. « À prendre » (migration 206) : ✋ sur les commandes non attribuées.
class LivreurHome extends StatefulWidget {
  const LivreurHome({
    super.key,
    required this.repository,
    required this.businesses,
    required this.email,
    required this.onSignOut,
    required this.onSessionExpired,
    required this.onNotifications,
    this.displayName = 'Mon compte',
    this.initialBusinessId,
    this.onExit,
    this.exitLabel,
    this.exitToGestion = false,
    this.onOpenShops,
    this.onDeleteAccount,
  });

  /// Boutique d'une alerte « Nouvelle livraison » touchée
  final String? initialBusinessId;

  final PartnerRepository repository;
  final List<PartnerBusiness> businesses;
  final String? email;

  /// Nom du compte, en tête du menu
  final String displayName;
  final Future<void> Function() onSignOut;

  /// Session expirée : déconnexion sans confirmation
  final Future<void> Function() onSessionExpired;
  final Future<void> Function() onNotifications;

  /// Compte qui gère aussi une boutique : retour à son espace ([exitLabel] = son
  /// nom). null : compte seulement livreur, rien derrière.
  final VoidCallback? onExit;
  final String? exitLabel;

  /// Le retour mène à l'espace Gestion (pas à une boutique gérée)
  final bool exitToGestion;

  /// Compte seulement livreur (« Mes livraisons » = accueil) : ouvre l'annuaire pour
  /// commander comme client. null : l'annuaire est déjà derrière.
  final VoidCallback? onOpenShops;

  /// Demande de suppression du compte (exigence des stores : un livreur peut créer
  /// son compte dans l'app, par son numéro)
  final VoidCallback? onDeleteAccount;

  @override
  State<LivreurHome> createState() => _LivreurHomeState();
}

/// Une livraison et sa boutique
typedef _Delivery = ({PartnerBusiness shop, PartnerOrder order});

/// Une commande à prendre et sa boutique
typedef _Claim = ({PartnerBusiness shop, ClaimableOrder order});

/// Onglets de « Mes livraisons »
enum LivreurTab { claim, deliver, done }

/// Onglet à montrer à la place de [current] quand il est vide et qu'un autre ne
/// l'est pas : au chargement (rien choisi encore) ou pendant une recherche. Un onglet
/// choisi par le livreur n'est jamais changé hors recherche. null : on ne bouge pas.
LivreurTab? livreurAutoTab({
  required LivreurTab current,
  required Map<LivreurTab, int> counts,
  required bool userPicked,
  required bool searching,
}) {
  if (userPicked && !searching) return null;
  if ((counts[current] ?? 0) > 0) return null;
  for (final tab in LivreurTab.values) {
    if ((counts[tab] ?? 0) > 0) return tab;
  }
  return null;
}

class _LivreurHomeState extends State<LivreurHome> with SingleTickerProviderStateMixin {
  /// À prendre / À livrer / Livrées : une liste courte par onglet, avec son compteur.
  /// S'ouvre sur « À livrer » : le travail en cours d'abord.
  late final TabController _tabs = TabController(
    length: LivreurTab.values.length,
    initialIndex: LivreurTab.deliver.index,
    vsync: this,
  )..addListener(_onTabChanged);

  /// Le livreur a touché un onglet lui-même (pas un changement automatique)
  bool _userPickedTab = false;
  bool _autoSwitching = false;

  void _onTabChanged() {
    if (_tabs.indexIsChanging) return;
    if (!_autoSwitching) _userPickedTab = true;
    if (mounted) setState(() {});
  }

  void _autoSelectTab(Map<LivreurTab, int> counts, bool searching) {
    final target = livreurAutoTab(
      current: LivreurTab.values[_tabs.index],
      counts: counts,
      userPicked: _userPickedTab,
      searching: searching,
    );
    if (target == null || _loading) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tabs.index == target.index) return;
      _autoSwitching = true;
      _tabs.index = target.index;
      _autoSwitching = false;
    });
  }

  /// Boutiques où ce compte livre (profil ELM, migration 230 ; sinon celles connues)
  late List<PartnerBusiness> _shops = widget.businesses;

  /// Filtre : id de boutique, null = toutes
  late String? _filter = widget.initialBusinessId;

  List<_Delivery> _orders = [];
  /// ✋ Commandes à prendre (migration 206)
  List<_Claim> _claimable = [];

  /// Espèces à remettre, PAR boutique (jamais additionnées) ; absente : migration 219 absente
  Map<String, LivreurCash> _cash = {};

  /// Boutiques qui demandent à le rattacher par son code (migration 231)
  List<LivreurLinkRequest> _linkRequests = [];

  /// Clients qui l’ont choisi comme livreur (migration 232)
  List<ClientLivreurRequest> _clientRequests = [];

  /// Migration 231 absente : une boutique à la fois (pas de « Toutes »)
  bool _oneAtATime = false;

  bool get _multi => _shops.length > 1;
  List<PartnerBusiness> get _visibleShops =>
      _filter == null ? _shops : _shops.where((s) => s.id == _filter).toList();
  bool _loading = true;
  String? _error;
  String? _busyId;

  /// Position enregistrée à « Livrée » (migration 215) : choix du livreur, null =
  /// pas encore demandé. [_askLocation] : carte affichée (pas encore choisi, ou
  /// autorisation expirée, « seulement cette fois »).
  bool? _recordLocation;
  bool _askLocation = false;
  bool _locationBusy = false;

  /// Retour dans l'app : livraisons relues (attribuées ou retirées entre-temps)
  AppLifecycleListener? _lifecycle;

  /// Alerte reçue app ouverte (« Nouvelle livraison », main levée…) : liste relue
  StreamSubscription<Uri>? _alerts;

  /// Recherche : nom ou numéro du client, référence
  final _searchField = TextEditingController();
  LivreurSearch _search = const LivreurSearch('');

  /// Commandes à prendre du numéro cherché (côté serveur) ; null : pas de
  /// recherche par numéro en cours
  List<_Claim>? _phoneMatches;
  bool _searchingPhone = false;
  Timer? _phoneDebounce;

  @override
  void initState() {
    super.initState();
    _load();
    _registerAlerts();
    _checkLocation();
    _lifecycle = AppLifecycleListener(onResume: () {
      _load(silent: true, quiet: true);
      _checkLocation();
    });
    _alerts = PushService.instance.foregroundLinks
        .where((link) => link.path.startsWith('/partenaire/'))
        .listen((_) => _load(silent: true, quiet: true));
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _alerts?.cancel();
    _phoneDebounce?.cancel();
    _searchField.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _checkLocation() async {
    final userId = widget.repository.userId;
    if (userId == null) return;
    final choice = await LocalStore.handoverLocation(userId);
    var ready = false;
    if (choice == true) {
      try {
        ready = await LocationService.isReady();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _recordLocation = choice;
      _askLocation = choice == null || (choice && !ready);
    });
  }

  Future<void> _setRecordLocation(bool value) async {
    final userId = widget.repository.userId;
    if (userId == null || _locationBusy) return;
    setState(() => _locationBusy = true);
    try {
      if (value) await LocationService.allowHandover();
      await LocalStore.setHandoverLocation(userId, value);
      if (!mounted) return;
      setState(() {
        _recordLocation = value;
        _askLocation = false;
      });
      showPartnerToast(
        context,
        value
            ? 'Activé : votre position est enregistrée à « Livrée » seulement'
            : 'Votre position n’est pas enregistrée. Vous pouvez l’activer dans le menu ⋮',
      );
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
      if (mounted) showPartnerToast(context, 'Activation impossible pour le moment. Réessayez.');
    } finally {
      if (mounted) setState(() => _locationBusy = false);
    }
  }

  /// « Livrée » : la position est lue au moment du tap, pendant la saisie du code, et
  /// envoyée une fois la commande livrée, sans faire attendre le livreur
  Future<bool> _deliver(PartnerOrder order) async {
    final repository = widget.repository;
    final position = _recordLocation == true ? LocationService.handoverPosition() : null;
    final delivered = await deliverWithCode(context, repository, order.id);
    if (delivered && position != null) {
      unawaited(position.then((p) async {
        if (p != null) await repository.recordHandoverLocation(order.id, p.point, p.accuracy);
      }));
    }
    return delivered;
  }

  void _onSearch(String value) {
    final search = LivreurSearch(value);
    _phoneDebounce?.cancel();
    setState(() {
      _search = search;
      if (!search.isPhone) {
        _phoneMatches = null;
        _searchingPhone = false;
      } else {
        _searchingPhone = true;
      }
    });
    if (search.isPhone) {
      _phoneDebounce = Timer(const Duration(milliseconds: 400), () => _searchPhone(search));
    }
  }

  /// Commandes à prendre d'un numéro de client : cherchées par le serveur, qui ne
  /// renvoie jamais les numéros (migration 207)
  Future<void> _searchPhone(LivreurSearch search) async {
    final shops = _visibleShops;
    try {
      // Une recherche par boutique : chacune ne renvoie que ses commandes
      final matches = <_Claim>[];
      for (final shop in shops) {
        final rows = await widget.repository.claimableOrders(shop.id, phone: search.digits);
        matches.addAll(rows.map((order) => (shop: shop, order: order)));
      }
      if (!mounted || _search.query != search.query) return;
      setState(() {
        _phoneMatches = matches;
        _searchingPhone = false;
      });
    } catch (e) {
      if (!mounted || _search.query != search.query) return;
      setState(() {
        _phoneMatches = const [];
        _searchingPhone = false;
      });
      showPartnerToast(
        context,
        e is PostgrestException && e.message.startsWith('NUMERO_TROP_COURT')
            ? partnerErrorMessage(e)
            : 'Recherche par numéro impossible pour le moment. Vérifiez votre connexion.',
      );
    }
  }

  void _clearSearch() {
    _searchField.clear();
    _onSearch('');
  }

  /// Ce téléphone est prévenu quand la boutique lui attribue une commande (migration 205)
  Future<void> _registerAlerts() async {
    try {
      final token = await PushService.instance.deviceToken();
      if (token == null) return;
      // Pour le compte (migration 233) : toutes ses boutiques, et les clients même sans
      // boutique. En premier : l'enregistrement par boutique n'en garde qu'une par téléphone.
      await widget.repository
          .registerLivreurPushDevice(token, PushService.instance.platform)
          .catchError((Object _) => false);
      // Boutique « invitée » (232) : pas dans son équipe, ses alertes passent par le compte
      for (final shop in _shops.where((s) => s.role != 'guest')) {
        await widget.repository.registerPartnerPushDevice(shop.id, token, PushService.instance.platform);
      }
    } catch (_) {
      // Migration 205 absente ou hors ligne : la liste reste à jour à l'ouverture
    }
  }

  /// Même menu latéral que l'espace boutique et l'espace gestion
  Widget _buildDrawer(BuildContext context) {
    final onExit = widget.onExit;
    final canPop = hasScreenBehind(context);
    final scheme = Theme.of(context).colorScheme;
    return PartnerDrawerShell(
      header: PartnerDrawerHeader(
        name: widget.displayName,
        subtitle: widget.email,
        // Une seule boutique : rappelée sous le nom (plusieurs : filtre sur l'écran)
        business: _shops.length == 1 ? _shops.first : null,
        businessCaption: 'Livreur',
      ),
      onLeave: onExit ?? (canPop ? () => Navigator.of(context).maybePop() : null),
      leaveLabel: onExit != null
          ? (widget.exitLabel == null ? 'Retour à ma boutique' : 'Retour à ${widget.exitLabel}')
          : 'Retour à l’annuaire',
      onSignOut: widget.onSignOut,
      children: [
        const UpdateBanner(),
        const DrawerGroupTitle('Livraisons'),
        DrawerItem(
          icon: Icons.badge_outlined,
          label: 'Mon code livreur',
          subtitle: 'À donner à une boutique ou à un client',
          onTap: closeDrawerThen(context, () => unawaited(_showMyCode())),
        ),
        if (_cash.isNotEmpty)
          DrawerItem(
            icon: Icons.payments_outlined,
            label: _cash.length == 1 ? _cash.values.first.accountTitle : 'Mon argent par boutique',
            onTap: closeDrawerThen(context, () => unawaited(_chooseCash())),
          ),
        if (widget.onOpenShops != null)
          DrawerItem(
            icon: Icons.storefront_outlined,
            label: 'Commander dans une boutique',
            subtitle: 'Vous êtes aussi client',
            onTap: closeDrawerThen(context, widget.onOpenShops!),
          ),
        const DrawerGroupTitle('Paramètres'),
        PartnerNotificationsItem(onTap: closeDrawerThen(context, () => unawaited(_openNotifications()))),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          secondary: Icon(Icons.my_location_rounded, color: scheme.onSurfaceVariant),
          title: const Text('Position à « Livrée »'),
          subtitle: const Text('Enregistrée une fois, comme preuve de livraison'),
          value: _recordLocation == true,
          onChanged: _locationBusy ? null : (value) => unawaited(_setRecordLocation(value)),
        ),
        ...partnerHelpItems(
          context,
          onContact: () => showContactSheet(context),
          onDeleteAccount: widget.onDeleteAccount,
        ),
      ],
    );
  }

  Future<void> _openNotifications() async {
    await widget.onNotifications();
    await _registerAlerts();
  }

  /// [quiet] : actualisation en arrière-plan, sans message si le réseau manque
  /// [done] : relecture après une action réussie — si elle échoue, le livreur
  /// garde la confirmation (sinon il croirait l'action ratée et la referait)
  Future<void> _load({bool silent = false, bool quiet = false, String? done}) async {
    // Écran quitté : myDeliveries rebasculerait l'en-tête partagé sur cette boutique
    if (!mounted) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final repo = widget.repository;
      // Lancée en parallèle : jamais d'erreur non rattrapée si la suite échoue
      final requestsLoad = repo.myLinkRequests().catchError((Object _) => <LivreurLinkRequest>[]);
      final clientLoad = repo.clientLivreurRequests().catchError((Object _) => <ClientLivreurRequest>[]);
      // Toutes les boutiques en une lecture (migration 231) ; sinon la première seule,
      // lue par l'en-tête x-business-id comme avant
      final all = await repo.myDeliveriesAllShops();
      final oneAtATime = all == null;
      final shops = [...(oneAtATime ? _shops : (await repo.myLivreurShops() ?? _shops))];
      if (shops.isEmpty) shops.addAll(_shops);
      // Livreur sans boutique (connecté par numéro, migration 233) : aucune lecture par boutique
      final current = shops.isEmpty ? null : shops.firstWhere((s) => s.id == _filter, orElse: () => shops.first);
      final readShops = oneAtATime ? [if (current != null) current] : shops.where((s) => s.role != 'guest').toList();
      final byId = {for (final s in shops) s.id: s};
      // Boutique dont il n'est pas livreur, qui lui a confié la commande d'un client
      // qui l'a choisi (migration 232) : ajoutée au filtre, sans « À prendre » ni argent
      // (commande payée d'avance)
      for (final (businessId, _, guestShop) in all ?? const <(String, PartnerOrder, PartnerBusiness?)>[]) {
        if (guestShop != null && !byId.containsKey(businessId)) {
          byId[businessId] = guestShop;
          shops.add(guestShop);
        }
      }
      final orders = all == null
          ? [if (current != null) for (final o in await repo.myDeliveries(current.id)) (shop: current, order: o)]
          : [
              for (final (businessId, order, _) in all)
                if (byId[businessId] != null) (shop: byId[businessId]!, order: order),
            ];
      // « À prendre » et argent de chaque boutique : toutes les boutiques EN MÊME
      // TEMPS (l'une après l'autre, l'écran attendait 2 appels par boutique). Ces
      // RPC prennent la boutique en paramètre, sans en-tête x-business-id partagé ;
      // chaque erreur est rattrapée à part (migration 206 absente, réseau) : une
      // boutique en échec ne vide pas les autres. Une session expirée arrive par
      // les lectures ci-dessus, attendues seules jusqu'au `on AuthException`.
      final perShop = await Future.wait([
        for (final shop in readShops)
          Future.wait<Object?>([
            repo.claimableOrders(shop.id).catchError((Object _) => <ClaimableOrder>[]),
            repo.livreurCash(shop.id).then<LivreurCash?>((c) => c, onError: (Object _) => null),
          ]).then((r) => (shop: shop, claims: r[0] as List<ClaimableOrder>, cash: r[1] as LivreurCash?)),
      ]);
      final claimable = <_Claim>[
        for (final r in perShop)
          for (final order in r.claims) (shop: r.shop, order: order),
      ];
      final cash = <String, LivreurCash>{
        for (final r in perShop)
          if (r.cash != null) r.shop.id: r.cash!,
      };
      final requests = await requestsLoad;
      final clientRequests = await clientLoad;
      if (!mounted) return;
      final newShops = shops.any((s) => !_shops.any((k) => k.id == s.id));
      setState(() {
        _shops = shops;
        _oneAtATime = oneAtATime;
        if (oneAtATime) {
          _filter = current?.id;
        } else if (_filter != null && !shops.any((s) => s.id == _filter)) {
          _filter = null;
        }
        _orders = orders;
        _claimable = claimable;
        _cash = cash;
        _linkRequests = requests;
        _clientRequests = clientRequests;
        _error = null;
      });
      // Boutique ajoutée (demande acceptée) : ce téléphone reçoit aussi ses alertes
      if (newShops) unawaited(_registerAlerts());
      // Recherche par numéro en cours : ses résultats suivent (main levée, attribuée…)
      if (_search.isPhone) unawaited(_searchPhone(_search));
      // Alertes « Commande attribuée » déjà démarrées, livrées ou retirées
      unawaited(PartnerAlertCleanup.sweep(widget.repository));
    } on AuthException {
      await widget.onSessionExpired();
    } catch (_) {
      if (!mounted || quiet) return;
      if (done != null) {
        showPartnerToast(context, '$done. Liste pas à jour : tirez vers le bas pour actualiser.');
      } else if (silent) {
        showPartnerToast(context, 'Actualisation impossible. Vérifiez votre connexion.');
      } else {
        setState(() => _error = 'Impossible de charger vos livraisons. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _claimAction(ClaimableOrder order, {bool release = false}) async {
    setState(() => _busyId = order.id);
    try {
      if (release) {
        await widget.repository.releaseClaim(order.id);
      } else {
        await widget.repository.claimOrder(order.id);
      }
      // Écran quitté pendant l'action (retour à la boutique gérée) : pas de relecture,
      // elle rebasculerait l'en-tête x-business-id partagé sur cette boutique
      if (!mounted) return;
      final done = release ? 'Main baissée' : '✋ Noté : la boutique vous l’attribuera une fois prête';
      showPartnerToast(context, done);
      await _load(silent: true, done: done);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// [action] renvoie false si elle a été abandonnée : rien à annoncer
  Future<void> _run(PartnerOrder order, Future<Object?> Function() action, String success) async {
    setState(() => _busyId = order.id);
    try {
      final result = await action();
      // Écran quitté pendant l'action : pas de relecture (voir _claimAction)
      if (!mounted) return;
      if (result != false) showPartnerToast(context, success);
      await _load(silent: true, done: result != false ? success : null);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _collect(PartnerBusiness shop, PartnerOrder order) async {
    final currency = shop.currency;
    final method = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Encaisser ${formatCurrency(order.balanceDue, currency)}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.payments_outlined),
              title: const Text('Espèces'),
              onTap: () => Navigator.of(context).pop('cash'),
            ),
            ListTile(
              leading: const Icon(Icons.phone_android_outlined),
              title: const Text('Mobile money (Wave, Orange Money…)'),
              onTap: () => Navigator.of(context).pop('mobile_money'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (method == null || !mounted) return;
    await _run(
      order,
      () => widget.repository.collectOrderPayment(order, method),
      'Paiement de ${formatCurrency(order.balanceDue, currency)} encaissé',
    );
  }

  /// « Démarrer la livraison », puis rappel du code au client proposé
  Future<void> _start(PartnerBusiness shop, PartnerOrder order) async {
    var started = false;
    await _run(order, () async {
      await widget.repository.startDelivery(order.id);
      started = true;
      return true;
    }, 'Bonne route ! Commande en cours de livraison');
    if (!started || !mounted) return;
    await offerDeliveryCodeReminder(context, order, shopName: shop.name, currency: shop.currency);
  }

  /// « J'arrive » : notification au client, ou WhatsApp prêt à envoyer s'il n'a pas l'appli
  Future<void> _announce(PartnerBusiness shop, PartnerOrder order) async {
    bool? notified;
    await _run(order, () async => notified = await widget.repository.announceArrival(order.id), 'Le client est prévenu');
    if (notified != false || !mounted) return;
    final phone = order.customerPhone ?? '';
    if (digitsOnly(phone).length < 7) {
      showPartnerToast(context, 'Ce client n’a ni l’appli ni numéro : il ne peut pas être prévenu.');
      return;
    }
    final text = arrivingWhatsAppMessage(order, shopName: shop.name, currency: shop.currency);
    showPartnerToast(context, 'Ce client n’a pas l’appli : envoyez le message WhatsApp');
    await openExternal(
      context,
      Uri.parse('https://wa.me/${whatsAppNumber(phone)}?text=${Uri.encodeComponent(text)}'),
      failureMessage: 'Impossible d’ouvrir WhatsApp sur ce téléphone.',
    );
  }

  Future<void> _reportFailed(PartnerOrder order) async {
    final failure = await askDeliveryFailure(context);
    if (failure == null || !mounted) return;
    await _run(
      order,
      () => widget.repository.reportDeliveryFailed(order.id, failure.reason, failure.note),
      'Signalé : la boutique et le client sont prévenus',
    );
  }

  /// « Mon code livreur » (migration 230) : à donner à une boutique ou à un client.
  Future<void> _showMyCode() async {
    String? code;
    var offline = false;
    try {
      code = await widget.repository.myLivreurCode();
    } on PostgrestException {
      code = null; // migration 230 absente ou pas de profil
    } catch (_) {
      offline = true;
    }
    if (!mounted) return;
    if (code == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(offline
            ? 'Pas de connexion : réessayez dans un instant.'
            : 'Code livreur indisponible pour le moment. Réessayez plus tard.'),
      ));
      return;
    }
    final shown = code;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Mon code livreur ELM', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text('Le même pour toutes vos boutiques. Donnez-le à une boutique ou à un client.'),
              const SizedBox(height: 20),
              SelectableText(
                shown,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                    ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: shown));
                  if (!context.mounted) return;
                  Navigator.of(context).pop();
                  if (!mounted) return;
                  ScaffoldMessenger.of(this.context).showSnackBar(const SnackBar(content: Text('Code copié')));
                },
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copier'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openCash(PartnerBusiness shop) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => LivreurCashScreen(repository: widget.repository, business: shop)),
    );
    await _load(silent: true, quiet: true);
  }

  /// Menu « argent » : la boutique, s'il y en a plusieurs avec un compte
  Future<void> _chooseCash() async {
    final shops = _shops.where((s) => _cash.containsKey(s.id)).toList();
    if (shops.isEmpty) return;
    if (shops.length == 1) return _openCash(shops.first);
    final picked = await showModalBottomSheet<PartnerBusiness>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in shops)
              ListTile(
                leading: const Icon(Icons.storefront_outlined),
                title: Text(s.name),
                subtitle: Text(_cash[s.id]!.accountTitle),
                onTap: () => Navigator.of(context).pop(s),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) await _openCash(picked);
  }

  /// Filtre par boutique ; sans la migration 231, change la boutique lue
  Future<void> _setFilter(String? shopId) async {
    if (shopId == _filter) return;
    setState(() {
      _filter = shopId;
      _phoneMatches = null;
    });
    if (_oneAtATime) {
      _clearSearch();
      await _load();
    } else if (_search.isPhone) {
      unawaited(_searchPhone(_search));
    }
  }

  /// Un client l'a choisi (migration 232) : ✋ d'accord, ou refus
  /// Refus = définitif (la demande disparaît, sans retour possible) :
  /// confirmé d'abord, un tap de travers ne doit pas lâcher une livraison
  Future<bool> _confirmRefusal({required String title, required String message, required String action}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Retour')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _answerClient(ClientLivreurRequest request, bool accept) async {
    if (!accept &&
        !await _confirmRefusal(
          title: request.raised ? 'Ne plus livrer cette commande ?' : 'Refuser cette livraison ?',
          message: 'La commande de ${request.customerName.isEmpty ? 'ce client' : request.customerName} '
              'chez ${request.businessName} ne vous sera pas confiée. Vous ne pourrez pas revenir sur ce choix.',
          action: request.raised ? 'Je ne peux plus' : 'Refuser',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => _busyId = request.id);
    try {
      await widget.repository.respondClientLivreur(request.id, accept);
      if (!mounted) return;
      final done =
          accept ? '✋ Noté : ${request.businessName} vous confiera la commande une fois prête' : 'Livraison refusée';
      showPartnerToast(context, done);
      await _load(silent: true, done: done);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// La boutique demande à le rattacher (migration 231) : accepter ou refuser
  Future<void> _answerLink(LivreurLinkRequest request, bool accept) async {
    if (!accept &&
        !await _confirmRefusal(
          title: 'Refuser la demande de ${request.businessName} ?',
          message: 'Vous ne livrerez pas pour cette boutique et ne verrez pas ses commandes.',
          action: 'Refuser',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => _busyId = request.id);
    try {
      await widget.repository.answerLinkRequest(request.id, accept);
      if (!mounted) return;
      final done = accept ? 'Vous livrez maintenant pour ${request.businessName}' : 'Demande refusée';
      showPartnerToast(context, done);
      await _load(silent: true, done: done);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.livreurDeliveries);
    final search = _search;
    bool inFilter(PartnerBusiness shop) => _filter == null || shop.id == _filter;
    final shown = _orders.where((d) => inFilter(d.shop) && search.matchesOrder(d.order)).toList();
    final active = shown.where((d) => !d.order.isHandedOver).toList();
    final done = shown.where((d) => d.order.isHandedOver).toList();
    // Par numéro : réponse du serveur (vide en attendant) ; sinon par nom, ici
    final claimable = _phoneMatches ??
        (search.isPhone
            ? const <_Claim>[]
            : _claimable.where((c) => inFilter(c.shop) && search.matchesClaimable(c.order)).toList());
    final nothingFound =
        !search.isEmpty && !_searchingPhone && active.isEmpty && done.isEmpty && claimable.isEmpty;
    // Comptes d'argent à afficher : par boutique, non nuls (une seule boutique : même à 0
    // reste accessible par le menu)
    final cashShops = _shops.where((s) => inFilter(s) && (_cash[s.id]?.balance ?? 0) != 0).toList();
    final onExit = widget.onExit;
    // Compteurs des onglets : « À prendre » ne compte que ce qui est encore libre
    final counts = {
      LivreurTab.deliver: active.length,
      LivreurTab.claim: claimable.where((c) => !c.order.claimedByOther).length,
      LivreurTab.done: done.length,
    };
    _autoSelectTab(counts, !search.isEmpty);
    final tab = LivreurTab.values[_tabs.index];
    String label(String text, int count) => count > 0 ? '$text ($count)' : text;
    final scaffold = Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Mes livraisons'),
            Text(
              _filter != null
                  ? _shops.firstWhere((s) => s.id == _filter, orElse: () => _shops.first).name
                  : _multi
                      ? '${_shops.length} boutiques'
                      : _shops.isEmpty ? 'Livreur ELM' : _shops.first.name,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        // Compte qui gère aussi une boutique : le retour vers elle reste visible en
        // haut (le menu ☰ occupe la place de la flèche)
        actions: [
          if (onExit != null)
            TextButton.icon(
              onPressed: onExit,
              icon: Icon(widget.exitToGestion ? Icons.insights_outlined : Icons.storefront_outlined),
              label: Text(widget.exitToGestion ? 'Gestion' : 'Ma boutique'),
            ),
        ],
        bottom: _loading || _error != null
            ? null
            : TabBar(
                controller: _tabs,
                tabs: [
                  // Même ordre que LivreurTab
                  Tab(text: label('À prendre', counts[LivreurTab.claim]!)),
                  Tab(text: label('À livrer', counts[LivreurTab.deliver]!)),
                  Tab(text: label('Livrées', counts[LivreurTab.done]!)),
                ],
              ),
      ),
      drawer: _buildDrawer(context),
      body: _loading
          ? const ListSkeleton()
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(onPressed: _load, child: const Text('Réessayer')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(silent: true),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      ..._shopHeader(context, cashShops),
                      if (_orders.isNotEmpty || _claimable.isNotEmpty) ...[
                        TextField(
                          controller: _searchField,
                          onChanged: _onSearch,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            labelText: 'Rechercher un client',
                            hintText: 'Nom ou numéro de téléphone',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: search.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Effacer la recherche',
                                    onPressed: _clearSearch,
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                            helperText: search.digits.isNotEmpty && !search.isPhone
                                ? 'Commandes à prendre : saisissez au moins '
                                    '${LivreurSearch.minPhoneDigits} chiffres du numéro'
                                : null,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_searchingPhone)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 12),
                          child: LinearProgressIndicator(),
                        ),
                      if (nothingFound)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Text(
                            'Aucune commande pour « ${search.query.trim()} ».\n'
                            'Vérifiez le nom ou le numéro. Une commande déjà attribuée à un autre '
                            'livreur n’apparaît pas ici.',
                            textAlign: TextAlign.center,
                          ),
                        )
                      else
                        ...switch (tab) {
                          LivreurTab.deliver => [
                              if (_askLocation && active.isNotEmpty) ...[
                                HandoverLocationCard(
                                  busy: _locationBusy,
                                  onAccept: () => _setRecordLocation(true),
                                  onDecline: () => _setRecordLocation(false),
                                ),
                                const SizedBox(height: 12),
                              ],
                              for (final (:shop, :order) in active) ...[
                                _DeliveryCard(
                                  order: order,
                                  currency: shop.currency,
                                  shopName: _multi ? shop.name : null,
                                  busy: _busyId == order.id,
                                  onStart: () => _start(shop, order),
                                  onCollect: () => _collect(shop, order),
                                  onArriving: () => _announce(shop, order),
                                  onFailed: () => _reportFailed(order),
                                  onDelivered: () => _run(
                                    order,
                                    () => _deliver(order),
                                    'Commande livrée ✓',
                                  ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              if (active.isEmpty) ..._emptyDeliver(context, search.isEmpty),
                            ],
                          LivreurTab.claim => claimable.isNotEmpty
                              ? _claimSection(context, claimable)
                              : [
                                  _TabEmpty(
                                    icon: Icons.back_hand_outlined,
                                    message: search.isEmpty
                                        ? 'Aucune commande à prendre pour l’instant.\n'
                                            'Les livraisons que la boutique n’a encore confiées à personne '
                                            'apparaissent ici : levez la main ✋ pour en prendre une.'
                                        : 'Aucune commande à prendre pour cette recherche.',
                                  ),
                                ],
                          LivreurTab.done => done.isNotEmpty
                              ? [
                                  for (final (:shop, :order) in done)
                                    ListTile(
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                      leading: const Icon(Icons.check_circle_outline_rounded),
                                      title: Text((order.customerName ?? '').trim().isEmpty
                                          ? order.reference
                                          : order.customerName!.trim()),
                                      subtitle:
                                          Text(_multi ? '${shop.name} · ${order.displayAddress}' : order.displayAddress),
                                      trailing: Text(formatCurrency(order.total, shop.currency)),
                                    ),
                                ]
                              : [
                                  _TabEmpty(
                                    icon: Icons.check_circle_outline_rounded,
                                    message: search.isEmpty
                                        ? 'Aucune commande livrée ces dernières 24 h.'
                                        : 'Aucune commande livrée pour cette recherche.',
                                  ),
                                ],
                        },
                    ],
                  ),
                ),
    );
    if (onExit == null) return scaffold;
    // Retour (bouton ou geste) : l'espace de la boutique gérée, pas l'annuaire
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onExit();
      },
      child: scaffold,
    );
  }
}

/// ✋ « Je m'en charge » : commandes à livrer pas encore attribuées
extension on _LivreurHomeState {
  /// En haut de la liste : demandes des boutiques, filtre par boutique, argent par boutique
  List<Widget> _shopHeader(BuildContext context, List<PartnerBusiness> cashShops) {
    final theme = Theme.of(context);
    return [
      for (final r in _clientRequests)
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '🛵 ${r.customerName.isEmpty ? 'Un client' : r.customerName} vous choisit pour sa livraison',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    'Chez ${r.businessName}'
                        '${(r.businessAddress ?? '').trim().isNotEmpty ? ' · ${r.businessAddress!.trim()}' : ''}',
                    if ((r.deliveryAddress ?? '').trim().isNotEmpty) 'Livrer à : ${r.deliveryAddress!.trim()}',
                    '${r.itemCount} article${r.itemCount > 1 ? 's' : ''} · '
                        '${r.paid ? 'payée' : 'pas encore payée'} · ${formatDateTime(r.createdAt)}',
                    r.raised
                        ? '✋ Vous êtes d’accord : la boutique vous confiera la commande une fois payée.'
                        : 'Les frais de livraison se règlent entre le client et vous. '
                            'Vous n’encaissez rien pour la boutique : la commande est payée d’avance.',
                  ].join('\n'),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (!r.raised) ...[
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busyId != null ? null : () => _answerClient(r, true),
                          icon: const Text('✋'),
                          label: const Text('Je livre'),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ] else
                      const Spacer(),
                    TextButton(
                      onPressed: _busyId != null ? null : () => _answerClient(r, false),
                      child: Text(r.raised ? 'Je ne peux plus' : 'Refuser'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      for (final r in _linkRequests)
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${r.businessName} veut vous ajouter à ses livreurs', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  [
                    if ((r.businessAddress ?? '').trim().isNotEmpty) r.businessAddress!.trim(),
                    'En acceptant, vous verrez aussi ses livraisons ici. Votre argent reste compté boutique par boutique.',
                  ].join('\n'),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _busyId != null ? null : () => _answerLink(r, true),
                        child: const Text('Accepter'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: _busyId != null ? null : () => _answerLink(r, false),
                      child: const Text('Refuser'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      if (_multi) ...[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              if (!_oneAtATime) ...[
                ChoiceChip(
                  label: const Text('Toutes'),
                  selected: _filter == null,
                  onSelected: (_) => _setFilter(null),
                ),
                const SizedBox(width: 8),
              ],
              for (final s in _shops) ...[
                ChoiceChip(
                  label: Text(s.name),
                  selected: _filter == s.id,
                  onSelected: (_) => _setFilter(s.id),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
      for (final s in cashShops) ...[
        LivreurCashCard(
          cash: _cash[s.id]!,
          currency: s.currency,
          shopName: _multi ? s.name : null,
          onTap: () => _openCash(s),
        ),
        const SizedBox(height: 12),
      ],
    ];
  }

  /// « À livrer » vide : un livreur sans boutique apprend à donner son code
  List<Widget> _emptyDeliver(BuildContext context, bool noSearch) {
    if (!noSearch) {
      return const [_TabEmpty(icon: Icons.delivery_dining_outlined, message: 'Aucune livraison pour cette recherche.')];
    }
    if (_shops.isEmpty) {
      // Livreur sans boutique (connecté par numéro, migration 233)
      return [
        const _TabEmpty(
          icon: Icons.delivery_dining_outlined,
          message: 'Aucune livraison pour l’instant.\n'
              'Donnez votre code livreur à vos clients : ils le saisissent en commandant '
              'dans une boutique ELM, et la demande arrive ici. Une boutique peut aussi '
              'vous ajouter à ses livreurs avec ce code.',
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.icon(
            onPressed: _showMyCode,
            icon: const Icon(Icons.badge_outlined),
            label: const Text('Mon code livreur'),
          ),
        ),
      ];
    }
    return const [
      _TabEmpty(
        icon: Icons.delivery_dining_outlined,
        message: 'Aucune livraison attribuée.\n'
            'Les commandes que la boutique vous confie arrivent ici, avec l’adresse '
            'et le montant à encaisser. Tirez vers le bas pour actualiser.',
      ),
    ];
  }

  List<Widget> _claimSection(BuildContext context, List<_Claim> claimable) {
    final theme = Theme.of(context);
    // Limite PAR boutique (une fiche livreur par boutique, migration 206)
    final first = claimable.first.order;
    final oneShop = claimable.every((c) => c.shop.id == claimable.first.shop.id);
    final full = oneShop && first.myOpenCount >= first.claimLimit;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
        child: Row(
          children: [
            // Titre : l'onglet « À prendre »
            const Spacer(),
            if (oneShop)
              Text('✋ ${first.myOpenCount}/${first.claimLimit} en cours',
                  style: theme.textTheme.bodySmall?.copyWith(color: full ? theme.colorScheme.error : null)),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          full
              ? 'Vous avez ${first.claimLimit} commandes en cours : terminez-en une (payée et livrée) pour en prendre une autre.'
              : oneShop
                  ? 'Levez la main sur une commande que vous voulez livrer : la boutique vous la proposera en premier.'
                  : 'Levez la main sur une commande que vous voulez livrer : la boutique vous la proposera en premier. '
                      'Au plus ${first.claimLimit} commandes en cours par boutique.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
      for (final (:shop, order: c) in claimable)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            enabled: !c.claimedByOther,
            title: Text((c.customerName ?? '').trim().isEmpty ? 'Client' : c.customerName!.trim()),
            subtitle: Text([
              if (_multi) shop.name,
              if ((c.deliveryAddress ?? '').trim().isNotEmpty) c.deliveryAddress!.trim(),
              '${c.itemCount} article${c.itemCount > 1 ? 's' : ''} · ${formatCurrency(c.total, shop.currency)}'
                  '${c.cashOnDelivery ? ' · à encaisser' : ''} · ${c.stageLabel}',
            ].join('\n')),
            isThreeLine: _multi || (c.deliveryAddress ?? '').trim().isNotEmpty,
            trailing: c.claimedByMe
                ? OutlinedButton(
                    onPressed: _busyId != null ? null : () => _claimAction(c, release: true),
                    child: const Text('✋ Pris · annuler'),
                  )
                : c.claimedByOther
                    ? const Text('Déjà pris')
                    : FilledButton(
                        onPressed: c.myOpenCount >= c.claimLimit || _busyId != null ? null : () => _claimAction(c),
                        style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                        child: Semantics(label: 'Je m’en charge', child: const Text('✋', style: TextStyle(fontSize: 20))),
                      ),
          ),
        ),
    ];
  }
}

/// Onglet vide : dit pourquoi, sous la recherche et les demandes
class _TabEmpty extends StatelessWidget {
  const _TabEmpty({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 40),
        child: PartnerEmptyState(icon: icon, message: message),
      );
}

class _DeliveryCard extends StatelessWidget {
  const _DeliveryCard({
    required this.order,
    required this.currency,
    required this.busy,
    required this.onStart,
    required this.onCollect,
    required this.onArriving,
    required this.onFailed,
    required this.onDelivered,
    this.shopName,
  });

  final PartnerOrder order;
  final String currency;

  /// Livreur de plusieurs boutiques : la boutique de la commande
  final String? shopName;
  final bool busy;
  final VoidCallback onStart;
  final VoidCallback onCollect;
  final VoidCallback onArriving;
  final VoidCallback onFailed;
  final VoidCallback onDelivered;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final address = order.displayAddress;
    final directions = order.directionsUri;
    final paid = !order.canCollect;

    final Widget action;
    if (!order.isOutForDelivery) {
      action = FilledButton.icon(
        onPressed: busy ? null : onStart,
        icon: const Icon(Icons.delivery_dining_outlined),
        label: Text(order.isDeliveryFailed ? 'Repartir chez le client' : 'Démarrer la livraison'),
      );
    } else if (!paid) {
      action = FilledButton.icon(
        // Frais pas encore fixés : le serveur refuse l'encaissement (migration 241)
        onPressed: busy || order.isDeliveryFeeToSet ? null : onCollect,
        icon: const Icon(Icons.payments_outlined),
        label: Text('Encaisser ${formatCurrency(order.balanceDue, currency)}'),
      );
    } else {
      action = FilledButton.icon(
        onPressed: busy ? null : onDelivered,
        icon: const Icon(Icons.task_alt_rounded),
        label: const Text('Marquer livrée'),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CustomerContactCard(
          name: order.customerName,
          phone: order.customerPhone,
          phone2: order.customerPhone2,
          extra: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusChip(
                    label: order.isDeliveryFailed
                        ? 'Non livrée'
                        : order.isOutForDelivery
                            ? 'À livrer · en route'
                            : 'À livrer',
                    tone: order.isDeliveryFailed ? StatusTone.warning : StatusTone.info,
                  ),
                  const SizedBox(width: 8),
                  Text(order.reference, style: theme.textTheme.bodySmall),
                ],
              ),
              if (shopName != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.storefront_outlined, size: 16, color: scheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        shopName!,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
              // Utile aussi au livreur suivant : ce qui a bloqué la dernière fois
              if (deliveryFailedText(order) case final failed?) ...[
                const SizedBox(height: 8),
                Text(
                  order.isDeliveryFailed
                      ? '$failed. La boutique voit avec le client : ne repartez qu’une fois d’accord avec elle.'
                      : 'Tentative précédente : $failed',
                  style: theme.textTheme.bodyMedium,
                ),
              ],
              if (address.isNotEmpty || directions != null) ...[
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      order.deliveryLocation != null ? Icons.location_on : Icons.place_outlined,
                      size: 18,
                      color: order.deliveryLocation != null ? scheme.error : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(address.isNotEmpty ? address : 'Position indiquée sur la carte'),
                    ),
                    if (directions != null)
                      TextButton(
                        onPressed: () => openExternal(context, directions),
                        child: const Text('Itinéraire'),
                      ),
                  ],
                ),
                if (order.deliveryLocation != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 24),
                    child: Text(
                      'Point exact choisi par le client sur la carte',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
              const SizedBox(height: 6),
              Text(
                order.items.map((i) => '${i.quantity} × ${i.name}').join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if ((order.notes ?? '').trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Note : ${order.notes!.trim()}',
                      style: theme.textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
                ),
              if (order.isDeliveryFeeToSet)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Frais de livraison pas encore fixés : appelez la boutique avant d’encaisser.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      paid ? 'Déjà payée' : (order.isCashOnDelivery ? 'À encaisser à la livraison' : 'Reste à encaisser'),
                    ),
                  ),
                  Text(
                    formatCurrency(paid ? order.total : order.balanceDue, currency),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: paid ? null : scheme.error,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (busy) const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
        if (order.isOutForDelivery && order.canReportDelivery) ...[
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy || order.deliveryArrivingAt != null ? null : onArriving,
                  icon: Icon(order.deliveryArrivingAt != null ? Icons.check_rounded : Icons.campaign_outlined),
                  label: Text(order.deliveryArrivingAt != null ? 'Client prévenu' : 'J’arrive'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: busy ? null : onFailed,
                  style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                  child: const Text('Non livrée'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        action,
      ],
    );
  }
}
