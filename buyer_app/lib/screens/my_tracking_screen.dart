import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/my_order.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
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
    this.initialTab = MySpaceTab.orders,
  });

  final BoutiqueRepository repository;
  final LocalStore store;
  final MySpaceTab initialTab;

  @override
  State<MyTrackingScreen> createState() => _MyTrackingScreenState();
}

enum MySpaceTab { orders, services }

class _MyTrackingScreenState extends State<MyTrackingScreen> {
  List<MyOrder>? _orders;
  List<TrackedRequest>? _requests;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final local = await widget.store.myOrders();
    final hidden = await widget.store.hiddenOrders();
    final requests = await widget.store.trackedRequests();
    if (!mounted) return;
    setState(() {
      _orders = mergeMyOrders(local, const [], hidden: hidden);
      _requests = requests;
    });
    await Future.wait([_syncAccount(local, hidden), _refreshLocalStatuses(local)]);
  }

  /// Boutiques liées au compte client : ordres de travail (rejoignent la liste des
  /// suivis) et commandes passées avec le numéro du compte.
  Future<void> _syncAccount(List<MyOrder> local, Set<String> hidden) async {
    if (!ClientAccount.instance.hasAccount) return;
    try {
      final results = await Future.wait([
        ClientAccount.instance.overview(),
        ClientAccount.instance.purchases(),
      ]);
      final purchases = results[1] as List<MyOrder>;
      final synced = await widget.store.trackedRequests();
      final freshLocal = await widget.store.myOrders();
      if (!mounted) return;
      setState(() {
        _requests = synced;
        _orders = mergeMyOrders(freshLocal, purchases, hidden: hidden);
      });
    } catch (_) {
      // Hors ligne : les listes du téléphone restent affichées
    }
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

  Future<void> _forgetRequest(TrackedRequest request) async {
    final next = await widget.store.forgetTracking(request.token);
    // Retiré = plus notifié : abonnement du suivi et ordre lié au compte client
    PushService.instance.unsubscribe(request.token);
    ClientAccount.instance.forgetOrder(request.token);
    if (!mounted) return;
    setState(() => _requests = next);
    _toast('${request.label} retiré de vos suivis');
  }

  Future<void> _hideOrder(MyOrder order) async {
    await widget.store.hideOrder(order.key);
    if (!mounted) return;
    setState(() => _orders = _orders?.where((o) => o.key != order.key).toList());
    _toast('Commande retirée de votre espace');
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final hasAccount = ClientAccount.instance.hasAccount;
    final openOrders = _orders?.where((o) => o.isOpen).length ?? 0;
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab.index,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Mon espace'),
          actions: [
            IconButton(
              tooltip: 'Mon code client',
              icon: const Icon(Icons.qr_code_2_rounded),
              onPressed: _openClientAccount,
            ),
          ],
          bottom: TabBar(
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
              const Tab(text: 'Services'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildOrders(hasAccount),
            _buildRequests(hasAccount),
          ],
        ),
      ),
    );
  }

  Widget _buildOrders(bool hasAccount) {
    final orders = _orders;
    if (orders == null) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasAccount)
            _ClientCodeBanner(
              title: 'Retrouvez aussi vos achats en boutique',
              body: 'Créez votre code client et montrez-le au comptoir : vos achats et commandes '
                  'de cette boutique arriveront ici.',
              onOpen: _openClientAccount,
            ),
          if (orders.isEmpty)
            const _EmptyState(
              icon: Icons.shopping_bag_outlined,
              text: 'Vos commandes apparaîtront ici avec leur avancement : celles passées dans l’app '
                  'et les achats des boutiques qui ont scanné votre code client.',
            )
          else
            for (final order in orders)
              _OrderCard(order: order, onTap: () => _openOrder(order), onHide: () => _hideOrder(order)),
        ],
      ),
    );
  }

  Widget _buildRequests(bool hasAccount) {
    final requests = _requests;
    if (requests == null) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (!hasAccount)
            _ClientCodeBanner(
              title: 'Suivez vos réparations et services',
              body: 'Créez votre code client et montrez-le au comptoir : vous serez prévenu ici à chaque étape, '
                  'sans avoir à appeler.',
              onOpen: _openClientAccount,
            ),
          if (requests.isEmpty)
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
                  subtitle: Text('${request.businessName} · ${formatDateTime(request.createdAt)}'),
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
class _ClientCodeBanner extends StatelessWidget {
  const _ClientCodeBanner({required this.title, required this.body, required this.onOpen});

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
              Icon(Icons.qr_code_2_rounded, size: 36, color: scheme.onPrimaryContainer),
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
