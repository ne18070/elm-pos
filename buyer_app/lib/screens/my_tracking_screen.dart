import 'dart:async';

import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/appointment.dart';
import '../models/loyalty.dart';
import '../models/my_order.dart';
import '../models/my_space_summary.dart';
import '../services/app_rating.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'appointment_screens.dart';
import 'client_account_screen.dart';
import 'order_detail_screen.dart';
import 'tracking_screen.dart';

/// « Mon espace » : tout ce que le client a en cours avec les boutiques —
/// ses commandes (passées dans l'app, ou achats des boutiques liées avec son numéro)
/// et ses ordres de travail / demandes de service.
class MyTrackingScreen extends StatefulWidget {
  const MyTrackingScreen({
    super.key,
    required this.repository,
    required this.store,
    this.initialTab,
    this.openOrderRef,
    this.openAppointmentToken,
  });

  final BoutiqueRepository repository;
  final LocalStore store;
  /// Onglet demandé (notification) ; null : celui qui a quelque chose en cours
  /// (MySpaceSummary.opensOnServices), Commandes d'abord
  final MySpaceTab? initialTab;

  /// Notification d'une commande : jeton ou id, ouvert dès qu'il est connu
  final String? openOrderRef;

  /// Notification d'un rendez-vous : son jeton
  final String? openAppointmentToken;

  @override
  State<MyTrackingScreen> createState() => _MyTrackingScreenState();
}

enum MySpaceTab { orders, services, loyalty }

class _MyTrackingScreenState extends State<MyTrackingScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: MySpaceTab.values.length,
    vsync: this,
    initialIndex: (widget.initialTab ?? MySpaceTab.orders).index,
  )..addListener(_onTabChanged);

  /// Onglet touché par le client : plus jamais changé à sa place
  bool _userPickedTab = false;
  bool _autoSwitching = false;

  void _onTabChanged() {
    if (!_tabs.indexIsChanging && !_autoSwitching) _userPickedTab = true;
  }

  MySpaceSummary get _summary => MySpaceSummary.of(
        orders: _orders ?? const [],
        requests: _requests ?? const [],
        statuses: _statuses,
        appointments: _appointments,
        removing: _removing,
      );

  /// Ouvert sans onglet demandé : sur Services quand seul un service est en cours.
  /// Relu après chaque étape du chargement (le compte peut ajouter des suivis).
  void _autoOpenTab() {
    if (!mounted || widget.initialTab != null || _userPickedTab) return;
    if (_tabs.index != MySpaceTab.orders.index || !_summary.opensOnServices) return;
    _autoSwitching = true;
    _tabs.index = MySpaceTab.services.index;
    _autoSwitching = false;
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }
  List<MyOrder>? _orders;
  List<TrackedRequest>? _requests;
  List<LoyaltyCard>? _cards;
  List<Appointment> _appointments = const [];

  /// Dernier statut connu de chaque suivi (jeton) : affiché dans la liste, sans
  /// avoir à ouvrir chaque réparation pour savoir où elle en est
  Map<String, TrackedStatus> _statuses = const {};

  /// Cartes de fidélité pas chargées (réseau) : on le dit, plutôt qu'un faux
  /// « aucune carte » qui ferait croire les points perdus
  bool _loyaltyFailed = false;

  /// Éléments retirés à l'écran, en attente de la fin du message « Annuler »
  /// (clés `order:…`, `request:…`, `appointment:…`) : masqués même si une
  /// relecture les ramène entre-temps
  final Set<String> _removing = {};
  late String? _pendingOrderRef = widget.openOrderRef;

  /// Ouvre la commande de la notification dès qu'elle apparaît dans la liste
  void _openPendingOrder() {
    final ref = _pendingOrderRef;
    if (ref == null) return;
    final match = _orders?.where((o) => o.token == ref || o.id == ref).firstOrNull;
    if (match == null) return;
    _pendingOrderRef = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openOrder(match);
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final local = await widget.store.myOrders();
    final hidden = await widget.store.hiddenOrders();
    final requests = await widget.store.trackedRequests();
    final appointments = await widget.store.myAppointments();
    final statuses = await widget.store.trackedStatuses();
    if (!mounted) return;
    setState(() {
      _orders = mergeMyOrders(local, const [], hidden: hidden);
      _requests = requests;
      _appointments = appointments;
      _statuses = statuses;
    });
    _autoOpenTab();
    _openPendingOrder();
    _openPendingAppointment();
    unawaited(_refreshAppointments(appointments));
    await Future.wait([_syncAccount(local, hidden), _refreshLocalStatuses(local)]);
    _openPendingOrder();
    // Après la synchro du compte : elle a pu ajouter des suivis
    await _refreshRequestStatuses();
    _autoOpenTab();
    unawaited(_noteSuccesses());
  }

  /// Commandes en ligne pour la note de l'app (AppRating) : en cours = vues ici
  /// avant leur réussite ; livrées / retirées = comptées, sans demander la note
  /// ici — la liste ne sait pas si l'avis sur la boutique reste à donner. La
  /// demande vient de l'écran de la commande.
  Future<void> _noteSuccesses() async {
    final online = (_orders ?? const <MyOrder>[]).where((o) => o.isOnline);
    String? key(MyOrder o) => AppRating.orderKey(token: o.token, id: o.id);
    await AppRating.noteOpen(online.where((o) => o.isOpen).map(key));
    await AppRating.recordSuccesses(online.where((o) => o.stage == MyOrderStage.done).map(key));
  }

  /// Boutiques liées au compte client : ordres de travail (rejoignent la liste des
  /// suivis) et commandes passées avec le numéro du compte.
  Future<void> _syncAccount(List<MyOrder> local, Set<String> hidden) async {
    if (!ClientAccount.instance.hasAccount) {
      if (mounted) setState(() => _cards = const []);
      return;
    }
    // Fidélité à part : une erreur ici ne doit pas masquer les commandes
    unawaited(_loadLoyalty());
    try {
      // « Mon espace » du compte (autre téléphone, réinstallation) : ce qui manque
      // ici est ajouté avant d'afficher, puis réabonné aux notifications
      final restored = await ClientAccount.instance.syncItems().catchError((Object _) => 0);
      if (restored > 0) unawaited(PushService.instance.refreshSubscriptions());
      final results = await Future.wait([
        ClientAccount.instance.overview(),
        ClientAccount.instance.purchases(),
      ]);
      final purchases = results[1] as List<MyOrder>;
      final synced = await widget.store.trackedRequests();
      final freshLocal = await widget.store.myOrders();
      final appointments = await widget.store.myAppointments();
      if (!mounted) return;
      setState(() {
        _requests = synced;
        _orders = mergeMyOrders(freshLocal, purchases, hidden: hidden);
        _appointments = appointments;
      });
    } catch (_) {
      // Hors ligne : les listes du téléphone restent affichées
    }
  }

  late String? _pendingAppointment = widget.openAppointmentToken;

  void _openPendingAppointment() {
    final token = _pendingAppointment;
    if (token == null) return;
    _pendingAppointment = null;
    final known = _appointments.where((a) => a.token == token).firstOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final appointment = known ?? await widget.repository.appointment(token).catchError((_) => null);
      if (appointment != null && mounted) await _openAppointment(appointment);
    });
  }

  /// État à jour des rendez-vous en cours (réponse de la boutique)
  Future<void> _refreshAppointments(List<Appointment> appointments) async {
    var changed = false;
    for (final a in appointments.where((a) => a.isOpen).take(10)) {
      try {
        final fresh = await widget.repository.appointment(a.token);
        if (fresh == null) continue;
        await widget.store.saveAppointment(fresh);
        changed = true;
      } catch (_) {
        break;
      }
    }
    if (!changed || !mounted) return;
    final list = await widget.store.myAppointments();
    if (mounted) setState(() => _appointments = list);
  }

  Future<void> _openAppointment(Appointment appointment) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppointmentDetailScreen(
          appointment: appointment,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
    final list = await widget.store.myAppointments();
    if (mounted) setState(() => _appointments = list);
  }

  Future<void> _forgetAppointment(Appointment appointment) => _removeWithUndo(
        'appointment:${appointment.token}',
        'Rendez-vous retiré de votre espace',
        () async {
          await widget.store.forgetAppointment(appointment.token);
          final list = await widget.store.myAppointments();
          if (mounted) setState(() => _appointments = list);
        },
      );

  /// Retrait avec « Annuler » : l'élément disparaît tout de suite, mais rien n'est
  /// effacé (téléphone, notifications, compte client) avant la fermeture du
  /// message sans « Annuler » — un autre retrait, ou l'écran quitté, la valident.
  Future<void> _removeWithUndo(String key, String message, Future<void> Function() commit) async {
    setState(() => _removing.add(key));
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final reason = await messenger
        .showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 5),
            // Avec une action, un SnackBar reste affiché par défaut jusqu'à un geste
            persist: false,
            action: SnackBarAction(label: 'Annuler', onPressed: () {}),
          ),
        )
        .closed;
    if (reason == SnackBarClosedReason.action) {
      if (mounted) setState(() => _removing.remove(key));
      return;
    }
    try {
      await commit();
    } finally {
      _removing.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _loadLoyalty() async {
    if (_loyaltyFailed && mounted) setState(() => _loyaltyFailed = false);
    try {
      final cards = await ClientAccount.instance.loyalty();
      if (mounted) setState(() => _cards = cards);
    } catch (_) {
      // Cartes déjà affichées : on les garde ; sinon, message et « Réessayer »
      if (mounted && _cards == null) setState(() => _loyaltyFailed = true);
    }
  }

  /// Statut à jour des suivis pas encore terminés (payé / annulé ne bougent plus)
  Future<void> _refreshRequestStatuses() async {
    final requests = _requests ?? const <TrackedRequest>[];
    final updates = <String, TrackedStatus>{};
    for (final request in requests.where((r) => !(_statuses[r.token]?.isFinal ?? false)).take(15)) {
      try {
        final data = await widget.repository.tracking(request.token);
        updates[request.token] = TrackedStatus(status: data.status, label: data.statusLabel);
      } on TrackingException {
        continue; // lien expiré ou retiré par la boutique : les autres peuvent répondre
      } catch (_) {
        break; // hors ligne : inutile d'insister sur les suivants
      }
    }
    if (updates.isEmpty) return;
    final next = await widget.store.saveTrackedStatuses(updates);
    if (mounted) setState(() => _statuses = next);
  }

  /// Statut à jour des commandes en ligne encore ouvertes, relu par leur jeton.
  Future<void> _refreshLocalStatuses(List<MyOrder> local) async {
    final open = local.where((o) => o.token != null && (o.isOpen || o.stage == MyOrderStage.unknown)).take(10);
    var changed = false;
    for (final order in open) {
      try {
        final detail = await widget.repository.order(order.token!);
        if (detail == null) continue;
        await widget.store.saveMyOrder(
          order.mergedWith(
            MyOrder(
              id: detail.id,
              token: order.token,
              businessName: order.businessName,
              currency: order.currency,
              createdAt: order.createdAt,
              total: detail.total,
              status: detail.status,
              source: 'boutique',
              deliveryType: detail.deliveryType,
              deliveryStatus: detail.deliveryStatus,
              deliveryCode: detail.deliveryCode,
              paymentMethod: detail.paymentMethod,
              ownLivreur: detail.ownLivreur,
            ),
          ),
        );
        changed = true;
      } catch (_) {
        break; // hors ligne : inutile d'insister sur les suivantes
      }
    }
    if (!changed || !mounted) return;
    final current = _orders ?? const <MyOrder>[];
    final refreshed = await widget.store.myOrders();
    final hidden = await widget.store.hiddenOrders();
    if (!mounted) return;
    setState(() => _orders = mergeMyOrders(refreshed, current.where((o) => !o.placedInApp).toList(), hidden: hidden));
  }

  Future<void> _openClientAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ClientAccountScreen(store: widget.store, repository: widget.repository),
      ),
    );
    if (mounted) setState(() {});
    await _load();
  }

  Future<void> _openRequest(TrackedRequest request) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TrackingScreen(token: request.token, repository: widget.repository, store: widget.store),
      ),
    );
    await _load();
  }

  Future<void> _openOrder(MyOrder order) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OrderDetailScreen(order: order, repository: widget.repository, store: widget.store),
      ),
    );
    await _load();
  }

  Future<void> _forgetRequest(TrackedRequest request) => _removeWithUndo(
        'request:${request.token}',
        '${request.label} retiré de vos suivis',
        () async {
          final next = await widget.store.forgetTracking(request.token);
          // Retiré = plus notifié : abonnement du suivi et ordre lié au compte client
          PushService.instance.unsubscribe(request.token);
          ClientAccount.instance.forgetOrder(request.token);
          if (mounted) setState(() => _requests = next);
        },
      );

  Future<void> _hideOrder(MyOrder order) => _removeWithUndo(
        'order:${order.key}',
        // En cours : le client doit savoir qu'il ne la suivra plus ici
        order.isOpen ? 'Commande en cours retirée : vous ne la suivrez plus ici' : 'Commande retirée de votre espace',
        () async {
          await widget.store.hideOrder(order.key);
          if (mounted) setState(() => _orders = _orders?.where((o) => o.key != order.key).toList());
        },
      );

  @override
  Widget build(BuildContext context) {
    final hasAccount = ClientAccount.instance.hasAccount;
    final summary = _summary;
    final openOrders = summary.openOrders;
    final openServices = summary.openServices;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mon espace'),
        actions: [
          IconButton(
            tooltip: 'Mon compte client',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: _openClientAccount,
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Commandes'),
                  if (openOrders > 0) ...[
                    const SizedBox(width: 6),
                    Badge(label: Text('$openOrders')),
                  ],
                ],
              ),
            ),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Services'),
                  if (openServices > 0) ...[
                    const SizedBox(width: 6),
                    Badge(label: Text('$openServices')),
                  ],
                ],
              ),
            ),
            const Tab(text: 'Fidélité'),
          ],
        ),
      ),
      // Pages gardées en mémoire : au retour sur un onglet, sa liste est à la même position
      body: TabBarView(
        controller: _tabs,
        children: [
          _KeepAlivePage(child: _buildOrders(hasAccount)),
          _KeepAlivePage(child: _buildRequests(hasAccount)),
          _KeepAlivePage(child: _buildLoyalty(hasAccount)),
        ],
      ),
    );
  }

  Widget _buildOrders(bool hasAccount) {
    final orders = _orders?.where((o) => !_removing.contains('order:${o.key}')).toList();
    if (orders == null) return const ListSkeleton();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasAccount)
            _ClientAccountBanner(
              title: 'Retrouvez aussi vos achats en boutique',
              body: 'Créez votre compte client et vérifiez votre numéro : vos boutiques sont liées dès votre '
                  'première commande, et leurs achats arrivent ici.',
              onOpen: _openClientAccount,
            ),
          if (orders.isEmpty)
            const _EmptyState(
              icon: Icons.shopping_bag_outlined,
              text: 'Vos commandes apparaîtront ici avec leur avancement : celles passées dans l’app, '
                  'et vos achats sur place dans les boutiques où vous avez déjà commandé avec votre compte client.',
            )
          else
            for (final order in orders)
              _OrderCard(order: order, onTap: () => _openOrder(order), onHide: () => _hideOrder(order)),
        ],
      ),
    );
  }

  Widget _buildRequests(bool hasAccount) {
    final requests = _requests?.where((r) => !_removing.contains('request:${r.token}')).toList();
    if (requests == null) return const ListSkeleton();
    final appointments = _appointments.where((a) => !_removing.contains('appointment:${a.token}')).toList();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (appointments.isNotEmpty) ...[
            const SectionTitle('Rendez-vous'),
            for (final a in appointments)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 16, right: 4),
                  leading: Icon(
                    a.status == 'confirmed' ? Icons.event_available_rounded : Icons.event_note_outlined,
                    color: a.needsClientAnswer ? Theme.of(context).colorScheme.tertiary : null,
                  ),
                  title: Text(
                    a.scheduledAt != null && (a.status == 'confirmed' || a.status == 'proposed')
                        ? formatWhenLong(a.scheduledAt!)
                        : '${formatDayLong(a.requestedDate)}, ${a.requestedSlotLabel}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text('${a.businessName} · ${a.currentLabel}'),
                  onTap: () => _openAppointment(a),
                  trailing: a.isActive
                      ? const Icon(Icons.chevron_right_rounded)
                      : IconButton(
                          tooltip: 'Retirer',
                          icon: const Icon(Icons.close),
                          onPressed: () => _forgetAppointment(a),
                        ),
                ),
              ),
            const SizedBox(height: 8),
            if (requests.isNotEmpty) const SectionTitle('Réparations et demandes'),
          ],
          if (!hasAccount)
            _ClientAccountBanner(
              title: 'Suivez vos réparations et services',
              body: 'Créez votre compte client et vérifiez votre numéro : vos boutiques sont liées dès votre '
                  'première commande, et vous êtes prévenu ici à chaque étape.',
              onOpen: _openClientAccount,
            ),
          if (requests.isEmpty && appointments.isEmpty)
            const _EmptyState(
              icon: Icons.assignment_outlined,
              text: 'Vos réparations, entretiens et demandes de service apparaîtront ici, '
                  'avec leur avancement.',
            )
          else
            for (final request in requests)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 16, right: 4),
                  leading: const Icon(Icons.assignment_outlined),
                  title: Text(request.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${request.businessName} · ${formatDateTime(request.createdAt)}'),
                      // Où en est la demande, sans l'ouvrir (« le client n'a jamais à appeler »)
                      if (_statuses[request.token] case final known? when known.label.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        ServiceStatusBadge(status: known.status, label: known.label),
                      ],
                    ],
                  ),
                  onTap: () => _openRequest(request),
                  trailing: IconButton(
                    tooltip: 'Retirer de mes suivis',
                    icon: const Icon(Icons.close),
                    onPressed: () => _forgetRequest(request),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

extension on _MyTrackingScreenState {
  Widget _buildLoyalty(bool hasAccount) {
    final cards = _cards;
    if (hasAccount && cards == null && _loyaltyFailed) {
      return ErrorView(
        message: 'Vos cartes de fidélité n’ont pas pu être chargées. Vos points ne sont pas perdus : '
            'vérifiez votre connexion.',
        onRetry: _loadLoyalty,
      );
    }
    if (hasAccount && cards == null) return const ListSkeleton(count: 2);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasAccount)
            _ClientAccountBanner(
              title: 'Cumulez des points chez vos boutiques',
              body: 'Créez votre compte client et vérifiez votre numéro : vos points de fidélité '
                  's’affichent ici, avec ce qu’il vous manque pour en profiter.',
              onOpen: _openClientAccount,
            ),
          if (hasAccount && cards!.isEmpty)
            const _EmptyState(
              icon: Icons.loyalty_outlined,
              text: 'Aucune carte de fidélité pour l’instant. Les boutiques liées qui proposent un '
                  'programme de points apparaîtront ici. Donnez votre numéro à la caisse pour cumuler.',
            )
          else if (cards != null)
            for (final card in cards) _LoyaltyCardView(card: card),
          if (hasAccount && cards != null && cards.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Les points se cumulent quand la boutique enregistre votre numéro à la caisse, '
                'et s’utilisent en boutique.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
        ],
      ),
    );
  }
}

class _LoyaltyCardView extends StatelessWidget {
  const _LoyaltyCardView({required this.card});

  final LoyaltyCard card;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final expiry = card.nextExpiry;
    String two(int v) => v.toString().padLeft(2, '0');
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: scheme.primaryContainer,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              children: [
                BoutiqueLogo(url: card.logoUrl, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    card.businessName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${card.balance} pts',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: scheme.onPrimaryContainer,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '= ${formatCurrency(card.value, card.currency)}',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (card.canRedeem)
                  Row(
                    children: [
                      Icon(Icons.redeem_rounded, color: scheme.primary, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Utilisables dès votre prochain passage : demandez-le à la caisse.',
                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  )
                else ...[
                  Text(
                    'Encore ${card.missingPoints} pts pour en profiter '
                    '(environ ${formatCurrency(card.spendToRedeem, card.currency)} d’achats)',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(value: card.progress, minHeight: 8),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  '1 point par ${formatCurrency(card.earnPer.toDouble(), card.currency)} dépensés · '
                  '1 point = ${formatCurrency(card.pointValue.toDouble(), card.currency)}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                if (expiry != null && card.balance > 0)
                  Text(
                    'Une partie de vos points expire le ${two(expiry.day)}/${two(expiry.month)}/${expiry.year}',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                if (card.recent.isNotEmpty) ...[
                  const Divider(height: 24),
                  for (final move in card.recent.take(3))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${move.label} · ${formatDateTime(move.createdAt).split(' à ').first}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          Text(
                            '${move.points > 0 ? '+' : ''}${move.points}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: move.points >= 0 ? scheme.primary : scheme.error,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({required this.order, required this.onTap, required this.onHide});

  final MyOrder order;
  final VoidCallback onTap;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (Color bg, Color fg) = switch (order.stage) {
      MyOrderStage.toPay => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      MyOrderStage.toHandOver => (scheme.primaryContainer, scheme.onPrimaryContainer),
      MyOrderStage.cancelled => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    final summary = order.itemsSummary;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BoutiqueLogo(url: order.logoUrl, size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            order.businessName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (order.total != null)
                          Text(
                            formatCurrency(order.total!, order.currency),
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                      ],
                    ),
                    if (summary.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
                          child: Text(
                            order.stageLabel,
                            style: theme.textTheme.labelMedium?.copyWith(color: fg, fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          '${order.isOnline ? 'En ligne' : 'En boutique'} · ${formatDateTime(order.createdAt)}',
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Plus',
                onSelected: (_) => onHide(),
                itemBuilder: (_) => const [PopupMenuItem(value: 'hide', child: Text('Retirer de mon espace'))],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Invitation à créer le compte client : commandes et ordres arrivent alors seuls.
class _ClientAccountBanner extends StatelessWidget {
  const _ClientAccountBanner({required this.title, required this.body, required this.onOpen});

  final String title;
  final String body;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: scheme.primaryContainer,
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.account_circle_outlined, size: 36, color: scheme.onPrimaryContainer),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimaryContainer)),
                    const SizedBox(height: 2),
                    Text(body, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onPrimaryContainer)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: scheme.onPrimaryContainer),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// Garde une page du TabBarView en mémoire (position de défilement comprise) quand on
/// passe à un autre onglet, comme les onglets de l'accueil.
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
