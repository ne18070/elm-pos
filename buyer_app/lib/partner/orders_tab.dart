import 'dart:async';

import 'package:flutter/material.dart';

import '../config.dart';
import '../models/order_problem.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'delivery_code_sheet.dart';
import 'delivery_departure.dart';
import 'delivery_failure.dart';
import 'order_delivery_fee.dart';
import 'order_problems.dart';
import 'partner_alert_cleanup.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

enum _OrderFilter { todo, all }

/// Recherche dans Commandes (même règle que l'Atelier) : nom du client, référence
/// (« #a1b2 » ou « a1b2 »), ou numéro — « 77 123 » retrouve +22177123… : seuls les
/// chiffres comptent, à partir de 3.
bool orderMatchesSearch(PartnerOrder order, String query) {
  var q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (q.startsWith('#')) q = q.substring(1);
  if (q.isEmpty) return true;
  final text = [order.customerName, order.reference, order.id]
      .whereType<String>()
      .any((v) => v.toLowerCase().contains(q));
  if (text) return true;
  final digits = digitsOnly(q);
  if (!RegExp(r'^[\d\s+().-]+$').hasMatch(q) || digits.length < 3) return false;
  return [order.customerPhone, order.customerPhone2].whereType<String>().any((p) => digitsOnly(p).contains(digits));
}

/// « Commandes » : commandes passées sur la boutique en ligne (site + app).
/// À traiter = encore à encaisser ou à remettre au client.
class PartnerOrdersTab extends StatefulWidget {
  const PartnerOrdersTab({
    super.key,
    required this.repository,
    required this.business,
    required this.onTodoCount,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Nombre de commandes à traiter, pour la pastille de la barre de navigation
  final ValueChanged<int> onTodoCount;

  @override
  State<PartnerOrdersTab> createState() => _PartnerOrdersTabState();
}

class _PartnerOrdersTabState extends State<PartnerOrdersTab> with AutomaticKeepAliveClientMixin {
  /// Commandes récentes (« Toutes »), par pages de [PartnerRepository.ordersPageSize]
  List<PartnerOrder> _recent = [];

  /// Toutes les commandes à traiter, quel que soit leur âge (« À traiter », pastille)
  List<PartnerOrder> _todo = [];

  /// Problèmes de clients auxquels la boutique doit répondre (migration 251)
  List<OrderProblem> _problems = [];

  /// Une page de commandes plus anciennes reste à lire
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _loading = true;
  String? _error;
  _OrderFilter _filter = _OrderFilter.todo;

  /// Retour dans l'app : commandes (et pastille) relues — elles ont pu être
  /// traitées sur le web entre-temps
  AppLifecycleListener? _lifecycle;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
    _lifecycle = AppLifecycleListener(onResume: () => _load(silent: true, quiet: true));
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  /// [quiet] : actualisation en arrière-plan, sans message si le réseau manque
  Future<void> _load({bool silent = false, bool quiet = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // Pages déjà ouvertes avec « Voir plus » relues en entier
      final pages = (_recent.length / PartnerRepository.ordersPageSize).ceil().clamp(1, 20);
      final problemsRead = _readProblems();
      final results = await Future.wait([
        widget.repository.boutiqueOrders(widget.business.id, limit: pages * PartnerRepository.ordersPageSize),
        widget.repository.openBoutiqueOrders(widget.business.id),
      ]);
      final problems = await problemsRead;
      if (!mounted) return;
      setState(() {
        if (problems != null) _problems = problems;
        _recent = results[0];
        _todo = results[1];
        _hasMore = _recent.length == pages * PartnerRepository.ordersPageSize;
        _error = null;
      });
      // Une commande à traiter ET à problème ne compte qu'une fois
      widget.onTodoCount({for (final o in _todo) o.id, for (final p in _problems) p.orderId}.length);
      // Alertes « Nouvelle commande » déjà traitées : retirées de la barre de notifications
      unawaited(PartnerAlertCleanup.sweep(widget.repository));
    } catch (_) {
      if (!mounted || quiet) return;
      if (silent) {
        showPartnerToast(context, 'Actualisation impossible. Vérifiez votre connexion.');
      } else {
        setState(() => _error = 'Impossible de charger les commandes. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// null : lecture impossible, la liste des commandes s'affiche quand même
  Future<List<OrderProblem>?> _readProblems() async {
    try {
      final all = await widget.repository.orderProblems(widget.business.id);
      return all.where((p) => p.awaitsShop && p.orderId != null).toList();
    } catch (_) {
      return null;
    }
  }

  /// La commande peut être ancienne, donc absente des listes déjà lues
  Future<void> _openProblem(OrderProblem problem) async {
    PartnerOrder? order = _all.where((o) => o.id == problem.orderId).firstOrNull;
    try {
      order ??= await widget.repository.boutiqueOrder(problem.orderId!);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
      return;
    }
    if (!mounted) return;
    if (order == null) {
      showPartnerToast(context, 'Cette commande a été supprimée. L’équipe ELM suit le problème.');
      return;
    }
    await _open(order);
  }

  /// « Voir plus » : page de commandes plus anciennes
  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.repository.boutiqueOrders(widget.business.id, offset: _recent.length);
      if (!mounted) return;
      setState(() {
        final known = {for (final o in _recent) o.id};
        _recent = [..._recent, ...page.where((o) => !known.contains(o.id))];
        _hasMore = page.length == PartnerRepository.ordersPageSize;
      });
    } catch (_) {
      if (mounted) showPartnerToast(context, 'Chargement impossible. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// « Toutes » : les commandes récentes, plus les commandes à traiter plus
  /// anciennes (jamais absentes de « Toutes » alors qu'elles sont « À traiter »)
  List<PartnerOrder> get _all {
    final known = {for (final o in _recent) o.id};
    return [..._recent, ..._todo.where((o) => !known.contains(o.id))]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  String _search = '';

  Future<void> _open(PartnerOrder order) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PartnerOrderScreen(repository: widget.repository, business: widget.business, order: order),
      ),
    );
    if (mounted) await _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const ListSkeleton();
    if (_error != null) {
      return Center(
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
      );
    }

    final todo = _todo;
    final all = _all;
    // Une recherche porte sur toutes les commandes lues : on cherche un client, pas un filtre
    final searching = _search.trim().isNotEmpty;
    final visible = searching
        ? all.where((o) => orderMatchesSearch(o, _search)).toList()
        : _filter == _OrderFilter.todo
            ? todo
            : all;
    final showMore = (searching || _filter == _OrderFilter.all) && _hasMore;
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_problems.isNotEmpty)
            SliverToBoxAdapter(child: OrderProblemsBanner(problems: _problems, onOpen: _openProblem)),
          if (all.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: TextField(
                  onChanged: (v) => setState(() => _search = v),
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Client, téléphone, référence…',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                ),
              ),
            ),
          if (!searching)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: SegmentedButton<_OrderFilter>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: _OrderFilter.todo, label: Text('À traiter (${todo.length})')),
                    // Pas de nombre : seules les commandes récentes sont lues
                    const ButtonSegment(value: _OrderFilter.all, label: Text('Toutes')),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (s) => setState(() => _filter = s.first),
                ),
              ),
            )
          else
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
          if (visible.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: PartnerEmptyState(
                icon: Icons.receipt_long_outlined,
                message: searching
                    ? 'Aucune commande pour « ${_search.trim()} ».'
                        '${_hasMore ? '\nLa recherche porte sur les commandes récentes : touchez « Voir les commandes '
                            'plus anciennes » pour chercher plus loin.' : ''}'
                    : all.isEmpty
                        ? 'Aucune commande en ligne pour l’instant.\n'
                            'Les commandes passées sur votre boutique (site et app ELM Boutique) arrivent ici.'
                        : 'Tout est traité : aucune commande à encaisser ou à remettre.',
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 24),
              sliver: SliverList.separated(
                itemCount: visible.length,
                separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
                itemBuilder: (context, index) => _OrderRow(
                  order: visible[index],
                  currency: widget.business.currency,
                  onTap: () => _open(visible[index]),
                ),
              ),
            ),
          // Recherche sans résultat : chercher aussi dans les commandes plus anciennes
          if (showMore && (visible.isNotEmpty || searching))
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                child: OutlinedButton(
                  onPressed: _loadingMore ? null : _loadMore,
                  child: _loadingMore
                      ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                      : const Text('Voir les commandes plus anciennes'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Statut d'une commande en ligne — même règle que le web (`onlineOrderStatus`,
/// renderer/lib/order-delivery.ts) :
///   Nouvelle → Payée · à préparer → En préparation → À livrer (· en route)
///   → Payée & Livrée (Payée & Retirée pour un retrait), ou Annulée.
/// L'étape (préparation, livreur) l'emporte sur le paiement : une commande payée
/// à la livraison passe de « À livrer · en route » à « Payée & Livrée ».
(String, StatusTone) orderStatusOf(PartnerOrder order) {
  if (order.status == 'refunded') return ('Remboursée', StatusTone.neutral);
  if (order.isCancelled) return ('Annulée', StatusTone.neutral);
  if (order.isHandedOver) {
    // Retrait en boutique : « Retirée », comme le voit le client. Remise sans
    // encaissement : seulement un retrait (une livraison doit être soldée avant
    // « Livrée », ENCAISSER_AVANT_LIVRAISON)
    final handedOver = order.isDelivery ? 'Livrée' : 'Retirée';
    return order.isPaid
        ? ('Payée & $handedOver', StatusTone.success)
        : ('$handedOver · à encaisser', StatusTone.warning);
  }
  if (order.isOutForDelivery) return ('À livrer · en route', StatusTone.info);
  if (order.isDeliveryFailed) return ('Non livrée · à relancer', StatusTone.warning);
  if (order.deliveryStatus == 'assigned') return ('À livrer', StatusTone.info);
  if (order.deliveryStatus == 'picking') return ('En préparation', StatusTone.info);
  // Payée d'avance mais pas encore traitée : en orange, c'est une action à faire
  // (surtout pas « Nouvelle », ni un « Payée » qui aurait l'air terminé)
  if (order.isPaid) return (order.isDelivery ? 'Payée · à préparer' : 'Payée · à remettre', StatusTone.warning);
  return ('Nouvelle', StatusTone.info);
}

class _OrderRow extends StatelessWidget {
  const _OrderRow({required this.order, required this.currency, required this.onTap});

  final PartnerOrder order;
  final String currency;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, tone) = orderStatusOf(order);
    final name = (order.customerName ?? '').trim();
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name.isEmpty ? 'Client sans nom' : name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(width: 8),
                      StatusChip(label: label, tone: tone),
                      if (order.hasPendingClaim)
                        const Padding(
                          padding: EdgeInsets.only(left: 6),
                          child: Text('✋', semanticsLabel: 'Un livreur se charge de cette commande'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${order.reference} · ${order.articleCount} article${order.articleCount > 1 ? 's' : ''} · '
                    '${order.isDelivery ? 'Livraison' : 'Retrait'}',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  Text(
                    formatDateTime(order.createdAt),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatCurrency(order.total, currency),
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (!order.isCancelled)
                  Text(
                    order.isPaid ? 'Payée' : 'Non payée',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: order.isPaid ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.error,
                    ),
                  ),
              ],
            ),
            Icon(Icons.chevron_right_rounded, color: theme.colorScheme.outline),
          ],
        ),
      ),
    );
  }
}

/// Détail d'une commande en ligne : encaisser, remettre au client, annuler.
class PartnerOrderScreen extends StatefulWidget {
  const PartnerOrderScreen({super.key, required this.repository, required this.business, required this.order});

  final PartnerRepository repository;
  final PartnerBusiness business;
  final PartnerOrder order;

  @override
  State<PartnerOrderScreen> createState() => _PartnerOrderScreenState();
}

class _PartnerOrderScreenState extends State<PartnerOrderScreen> {
  late PartnerOrder _order = widget.order;
  bool _busy = false;

  /// Problème signalé par le client (migration 251), s'il y en a un
  OrderProblem? _problem;

  /// Livreur attribué : a-t-il l'appli (migration 207) ? null : inconnu, rien à proposer
  LivreurAppStatus? _livreurStatus;

  @override
  void initState() {
    super.initState();
    // Commande ouverte : son alerte est vue
    unawaited(PartnerAlertCleanup.dismissOrder(widget.order.id));
    unawaited(_loadLivreurStatus());
    unawaited(_loadProblem());
  }

  Future<void> _loadProblem() async {
    try {
      final found = await widget.repository.orderProblems(widget.business.id, orderId: widget.order.id);
      if (mounted) setState(() => _problem = found.firstOrNull);
    } catch (_) {
      // Hors ligne : la commande reste utilisable
    }
  }

  Future<void> _replyProblem() async {
    final sent = await showOrderProblemReply(context, repository: widget.repository, orderId: _order.id);
    if (sent == true && mounted) showPartnerToast(context, 'Réponse envoyée au client');
    // Relu aussi sans envoi : réponse déjà donnée depuis le web, dossier clos par ELM…
    await _loadProblem();
  }

  String get _currency => widget.business.currency;

  Future<void> _loadLivreurStatus() async {
    final livreurId = _order.livreurId;
    if (livreurId == null) {
      if (_livreurStatus != null) setState(() => _livreurStatus = null);
      return;
    }
    try {
      final all = await widget.repository.livreursAppStatus(widget.business.id);
      if (!mounted || _order.livreurId != livreurId) return;
      setState(() => _livreurStatus = all[livreurId]);
    } catch (_) {
      // Migration 207 absente ou hors ligne : pas de proposition WhatsApp
    }
  }

  /// Livreur sans l'appli : WhatsApp s'ouvre sur son numéro avec la commande et le
  /// lien de téléchargement ; la boutique n'a plus qu'à envoyer
  Future<void> _notifyLivreurOnWhatsApp() async {
    final phone = _order.livreurPhone;
    if (phone == null || digitsOnly(phone).length < 7) return;
    final text = livreurWhatsAppMessage(
      _order,
      shopName: widget.business.name,
      currency: _currency,
      hasAccount: _livreurStatus?.hasAccount ?? true,
    );
    await openExternal(context, Uri.parse('https://wa.me/${whatsAppNumber(phone)}?text=${Uri.encodeComponent(text)}'));
  }

  /// [action] renvoie false si elle a été abandonnée : rien à annoncer
  Future<void> _run(Future<Object?> Function() action, String success) async {
    setState(() => _busy = true);
    try {
      final Object? result;
      try {
        result = await action();
      } catch (e) {
        if (mounted) showPartnerToast(context, partnerErrorMessage(e));
        return;
      }
      // L'action est FAITE. Une relecture impossible (réseau) n'est pas un échec :
      // annoncer une erreur ferait encaisser ou remettre une seconde fois.
      if (mounted && result != false) showPartnerToast(context, success);
      try {
        final fresh = await widget.repository.boutiqueOrder(_order.id);
        if (!mounted) return;
        final livreurBefore = _order.livreurId;
        setState(() {
          if (fresh != null) _order = fresh;
        });
        // Livreur attribué ou changé : a-t-il l'appli ?
        if (_order.livreurId != livreurBefore) unawaited(_loadLivreurStatus());
      } catch (_) {
        if (mounted && result != false) {
          showPartnerToast(context, '$success. Affichage pas à jour : revenez à la liste des commandes.');
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Commande relue avant d'afficher un montant : un paiement a pu être encaissé ailleurs
  /// (web, caisse) depuis son ouverture. Hors ligne : dernier état connu, le serveur refusera
  /// de toute façon un montant qui a changé (migrations 197 et 228).
  Future<void> _reload() async {
    setState(() => _busy = true);
    try {
      final fresh = await widget.repository.boutiqueOrder(_order.id);
      if (fresh != null && mounted) setState(() => _order = fresh);
    } catch (_) {
      // Dernier état connu
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _collect() async {
    await _reload();
    if (!mounted) return;
    if (!_order.canCollect) {
      showPartnerToast(context, 'Cette commande est déjà réglée.');
      return;
    }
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
                'Encaisser ${formatCurrency(_order.balanceDue, _currency)}',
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
            ListTile(
              leading: const Icon(Icons.credit_card_outlined),
              title: const Text('Carte bancaire'),
              onTap: () => Navigator.of(context).pop('card'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (method == null || !mounted) return;
    await _run(
      () => widget.repository.collectOrderPayment(_order, method),
      'Paiement de ${formatCurrency(_order.balanceDue, _currency)} enregistré',
    );
  }

  /// Frais « à voir avec la boutique » fixés, ou frais annoncés baissés
  Future<void> _setDeliveryFee() async {
    final fee = await showDialog<double>(
      context: context,
      builder: (_) => DeliveryFeeDialog(order: _order, currency: _currency),
    );
    if (fee == null || !mounted) return;
    bool? notified;
    await _run(() async {
      notified = await widget.repository.setDeliveryFee(_order.id, fee);
      return false; // Annoncé ci-dessous, selon que le client est prévenu ou non
    }, '');
    if (!mounted || notified == null) return;
    final phone = _order.customerPhone;
    if (notified! || digitsOnly(phone ?? '').length < 7) {
      showPartnerToast(context, notified! ? 'Frais enregistrés : le client est prévenu' : 'Frais de livraison enregistrés');
      return;
    }
    final tell = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Prévenir le client'),
        content: Text(
          'Frais enregistrés. Nouveau total : ${formatCurrency(_order.total, _currency)}.\n\n'
          'Ce client n’a pas l’appli : envoyez-lui le nouveau total par WhatsApp.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Plus tard')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('WhatsApp')),
        ],
      ),
    );
    if (tell != true || !mounted) return;
    final text = deliveryFeeWhatsAppMessage(_order, shopName: widget.business.name, currency: _currency);
    await openExternal(context, Uri.parse('https://wa.me/${whatsAppNumber(phone!)}?text=${Uri.encodeComponent(text)}'));
  }

  /// « Attribuer au livreur » : choix parmi les livreurs actifs (ou retrait)
  Future<void> _assign() async {
    List<PartnerLivreur> livreurs;
    setState(() => _busy = true);
    try {
      livreurs = await widget.repository.activeLivreurs(widget.business.id);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    // ✋ Le livreur qui s'est proposé en tête de liste (proposé par défaut)
    final claimId = _order.hasPendingClaim ? _order.livreurClaimId : null;
    if (claimId != null) {
      livreurs = [
        ...livreurs.where((l) => l.id == claimId),
        ...livreurs.where((l) => l.id != claimId),
      ];
    }
    // '' = retirer le livreur ; null = sheet fermée
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text('Attribuer au livreur', style: Theme.of(context).textTheme.titleLarge),
              ),
              if (livreurs.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: Text(
                    'Aucun livreur actif. Invitez un membre avec le rôle « Livreur » (site ELM › Administration › '
                    'Équipe) ou ajoutez vos livreurs dans « Gestion Livreurs ».',
                  ),
                ),
              for (final l in livreurs)
                ListTile(
                  leading: const Icon(Icons.delivery_dining_outlined),
                  title: Text(l.id == claimId ? '${l.name}  ✋' : l.name),
                  subtitle: l.id == claimId
                      ? const Text('S’est proposé pour cette commande')
                      : (l.phone == null ? null : Text(l.phone!)),
                  selected: l.id == claimId,
                  trailing: l.id == _order.livreurId ? const Icon(Icons.check_rounded) : null,
                  onTap: () => Navigator.of(context).pop(l.id),
                ),
              if (_order.livreurId != null)
                ListTile(
                  leading: const Icon(Icons.person_remove_outlined),
                  title: const Text('Retirer le livreur'),
                  onTap: () => Navigator.of(context).pop(''),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted || choice == _order.livreurId) return;
    await _run(
      () => widget.repository.assignLivreur(_order.id, choice.isEmpty ? null : choice),
      choice.isEmpty ? 'Livreur retiré' : 'Commande attribuée au livreur',
    );
  }

  Future<void> _prepare() => _run(
        () => widget.repository.prepareDelivery(_order.id),
        // Même mot que le statut affiché (picking = « En préparation »)
        'Commande en préparation : attribuez-la au livreur dès qu’elle est prête',
      );

  Future<void> _startDelivery() async {
    var started = false;
    await _run(() async {
      await widget.repository.startDelivery(_order.id);
      started = true;
      return true;
    }, 'Livraison démarrée : le client est prévenu');
    if (!started || !mounted) return;
    await offerDeliveryCodeReminder(context, _order, shopName: widget.business.name, currency: _currency);
  }

  /// Non livrée, dite par la boutique pour un livreur sans compte dans l'app
  Future<void> _reportFailed() async {
    final failure = await askDeliveryFailure(context);
    if (failure == null || !mounted) return;
    await _run(
      () => widget.repository.reportDeliveryFailed(_order.id, failure.reason, failure.note),
      'Livraison non aboutie enregistrée',
    );
  }

  Future<void> _relaunch() => _run(
        () => widget.repository.relaunchDelivery(_order.id),
        'Livraison relancée',
      );

  Future<void> _handOver() => _run(
        () => _order.isDelivery
            ? deliverWithCode(context, widget.repository, _order.id)
            : widget.repository.confirmHandOver(_order.id),
        _order.isDelivery ? 'Commande marquée livrée' : 'Commande marquée retirée',
      );

  Future<void> _cancel() async {
    await _reload();
    if (!mounted) return;
    if (!_order.canCancel) {
      showPartnerToast(context, 'Cette commande est déjà annulée.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Annuler cette commande ?'),
        content: Text(
          // La caisse et la comptabilité du tableau de bord comptent cet argent comme rendu
          _order.amountPaid > 0
              ? 'Rendez au client les ${formatCurrency(_order.amountPaid, _currency)} déjà versés : la caisse et la '
                  'comptabilité les comptent comme rendus. Les articles retournent en stock.'
              : 'Les articles retournent en stock. Prévenez le client que sa commande est annulée.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Garder')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Annuler la commande'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() => widget.repository.cancelOrder(_order), 'Commande annulée');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final order = _order;
    final (label, tone) = orderStatusOf(order);

    // Frais de livraison à fixer : d'abord eux, sinon la commande serait payée sans
    // les frais — le serveur refuse l'encaissement (migration 241)
    final collectButton = order.isDeliveryFeeToSet
        ? FilledButton.icon(
            onPressed: _busy ? null : _setDeliveryFee,
            icon: const Icon(Icons.local_shipping_outlined),
            label: const Text('Fixer les frais de livraison'),
          )
        : FilledButton.icon(
            onPressed: _busy ? null : _collect,
            icon: const Icon(Icons.payments_outlined),
            label: Text('Encaisser ${formatCurrency(order.balanceDue, _currency)}'),
          );
    final deliveredButton = FilledButton.icon(
      onPressed: _busy ? null : _handOver,
      icon: const Icon(Icons.local_shipping_outlined),
      label: const Text('Marquer livrée'),
    );
    final assignLabel = order.livreurId == null ? 'Attribuer au livreur' : 'Changer de livreur';

    // Commande à livrer (migration 204) :
    //  payée d'avance → Encaisser → Préparer pour livraison → Attribuer au livreur
    //    → Démarrer la livraison → Livrée
    //  paiement à la livraison → Préparer → Attribuer → Démarrer → Encaisser → Livrée
    final deliveryFlow = order.isDelivery && !order.isCancelled && !order.isHandedOver;
    final Widget? primary;
    final Widget? secondary;
    if (deliveryFlow) {
      if (!order.deliveryStepsOpen) {
        primary = collectButton;
        secondary = null;
      } else if (order.isToPrepare) {
        primary = FilledButton.icon(
          onPressed: _busy ? null : _prepare,
          icon: const Icon(Icons.inventory_2_outlined),
          label: const Text('Préparer pour livraison'),
        );
        secondary = null;
      } else if (order.isDeliveryFailed) {
        primary = FilledButton.icon(
          onPressed: _busy ? null : _relaunch,
          icon: const Icon(Icons.replay_rounded),
          label: const Text('Relancer la livraison'),
        );
        secondary = OutlinedButton(onPressed: _busy ? null : _assign, child: Text(assignLabel));
      } else if (order.isAwaitingDeparture) {
        if (order.livreurId == null && order.hasPendingClaim) {
          // ✋ Proposé par défaut : un tap pour lui attribuer
          primary = FilledButton.icon(
            onPressed: _busy
                ? null
                : () => _run(
                      () => widget.repository.assignLivreur(order.id, order.livreurClaimId),
                      'Commande attribuée à ${order.claimName ?? 'votre livreur'}',
                    ),
            icon: const Text('✋'),
            label: Text('Attribuer à ${order.claimName ?? 'ce livreur'}'),
          );
          secondary = OutlinedButton(onPressed: _busy ? null : _assign, child: const Text('Autre livreur'));
        } else if (order.livreurId == null) {
          primary = FilledButton.icon(
            onPressed: _busy ? null : _assign,
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(assignLabel),
          );
          secondary = null;
        } else {
          // Normalement le livreur démarre depuis son espace ; ici pour un livreur
          // sans compte dans l'app
          primary = FilledButton.icon(
            onPressed: _busy ? null : _startDelivery,
            icon: const Icon(Icons.delivery_dining_outlined),
            label: const Text('Démarrer la livraison'),
          );
          secondary = OutlinedButton(onPressed: _busy ? null : _assign, child: Text(assignLabel));
        }
      } else {
        // En route : le livreur encaisse (paiement à la livraison), puis « Livrée »
        primary = order.canCollect ? collectButton : deliveredButton;
        secondary = order.canReportDelivery
            ? OutlinedButton(onPressed: _busy ? null : _reportFailed, child: const Text('Non livrée'))
            : null;
      }
    } else {
      // Retrait en boutique (et commandes déjà livrées) : encaisser, puis remettre
      primary = order.canCollect
          ? collectButton
          : order.canHandOver
              ? FilledButton.icon(
                  onPressed: _busy ? null : _handOver,
                  icon: Icon(order.isDelivery ? Icons.local_shipping_outlined : Icons.storefront_outlined),
                  label: Text(order.isDelivery ? 'Marquer livrée' : 'Marquer retirée par le client'),
                )
              : null;
      // Encaissée sur place puis remise : les deux actions restent accessibles, une seule en avant
      secondary = order.canCollect && order.canHandOver
          ? OutlinedButton(
              onPressed: _busy ? null : _handOver,
              child: Text(order.isDelivery ? 'Marquer livrée' : 'Marquer retirée'),
            )
          : null;
    }

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text('Commande ${order.reference}'),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Row(
              children: [
                StatusChip(label: label, tone: tone),
                const SizedBox(width: 8),
                StatusChip(label: order.isDelivery ? 'Livraison' : 'Retrait en boutique'),
                const Spacer(),
                Text(
                  formatDateTime(order.createdAt),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            if (_problem case final problem?) ...[
              const SizedBox(height: 12),
              OrderProblemCard(problem: problem, onReply: _busy ? null : _replyProblem),
            ],
            if (order.isDelivery && !order.isCancelled) ...[
              const SizedBox(height: 10),
              _DeliveryInfo(order: order),
            ],
            if (order.isDeliveryFailed) ...[
              const SizedBox(height: 12),
              DeliveryFailedCard(order: order),
            ],
            if (order.isDeliveryFeeToSet) ...[
              const SizedBox(height: 12),
              DeliveryFeeToSetCard(onSet: _busy ? null : _setDeliveryFee),
            ],
            if (order.hasClientLivreurChoice) ...[
              const SizedBox(height: 12),
              _ClientLivreurCard(
                order: order,
                onAssign: _busy
                    ? null
                    : () => _run(
                          () => widget.repository.assignClientLivreur(order.id),
                          'Commande confiée à ${order.clientLivreurLabel ?? 'son livreur'}',
                        ),
                onDismiss: _busy
                    ? null
                    : () => _run(
                          () => widget.repository.dismissClientLivreur(order.id),
                          'Vous livrez avec vos livreurs',
                        ),
              ),
            ],
            // Livreur choisi par le client : il a forcément un compte et l'appli
            if (deliveryFlow &&
                order.livreurId != null &&
                order.clientLivreurStatus != 'assigned' &&
                _livreurStatus?.hasApp == false) ...[
              const SizedBox(height: 12),
              _LivreurWithoutAppCard(
                name: order.livreurName ?? 'Votre livreur',
                hasAccount: _livreurStatus!.hasAccount,
                hasPhone: digitsOnly(order.livreurPhone ?? '').length >= 7,
                onWhatsApp: _busy ? null : _notifyLivreurOnWhatsApp,
              ),
            ],
            const SizedBox(height: 14),
            CustomerContactCard(
              name: order.customerName,
              phone: order.customerPhone,
              phone2: order.customerPhone2,
              extra: order.isDelivery && order.directionsUri != null
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          order.deliveryLocation != null ? Icons.location_on : Icons.place_outlined,
                          size: 18,
                          color: order.deliveryLocation != null ? scheme.error : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            order.displayAddress.isNotEmpty ? order.displayAddress : 'Position indiquée sur la carte',
                          ),
                        ),
                        TextButton(
                          onPressed: () => openExternal(context, order.directionsUri!),
                          child: Text(order.deliveryLocation != null ? 'Voir le point' : 'Carte'),
                        ),
                      ],
                    )
                  : null,
            ),
            // Consignes du client (« appeler avant », « sans piment ») : à lire en préparant,
            // donc près du contact, pas sous les totaux
            if ((order.notes ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Note du client',
                          style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 4),
                      Text(order.notes!.trim()),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Articles', style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 6),
                    for (final item in order.items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 34,
                              child: Text('${item.quantity}×', style: theme.textTheme.bodyMedium),
                            ),
                            Expanded(child: Text(item.name, style: theme.textTheme.bodyMedium)),
                            const SizedBox(width: 8),
                            Text(formatCurrency(item.total, _currency), style: theme.textTheme.bodyMedium),
                          ],
                        ),
                      ),
                    const Divider(height: 20),
                    if (order.deliveryFee > 0 || order.canSetDeliveryFee)
                      _TotalLine(
                        label: 'Livraison',
                        value: order.isDeliveryFeeToSet
                            ? 'À fixer'
                            : order.deliveryFee > 0
                                ? formatCurrency(order.deliveryFee, _currency)
                                : 'Offerte',
                        color: order.isDeliveryFeeToSet ? scheme.error : null,
                      ),
                    if (order.canSetDeliveryFee && !order.isDeliveryFeeToSet)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _busy ? null : _setDeliveryFee,
                          child: const Text('Modifier les frais de livraison'),
                        ),
                      ),
                    _TotalLine(label: 'Total', value: formatCurrency(order.total, _currency), bold: true),
                    if (!order.isCancelled) ...[
                      _TotalLine(label: 'Déjà payé', value: formatCurrency(order.amountPaid, _currency)),
                      if (order.balanceDue > 0.005)
                        _TotalLine(
                          label: 'Reste à encaisser',
                          value: formatCurrency(order.balanceDue, _currency),
                          color: scheme.error,
                        ),
                    ],
                  ],
                ),
              ),
            ),
            if (order.handoverLabel != null) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(
                    order.handoverCheck == 'code' ? Icons.verified_outlined : Icons.info_outline_rounded,
                    size: 20,
                    color: order.handoverCheck == 'code' ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(order.handoverLabel!)),
                ],
              ),
            ],
            if (order.handoverPlaceLabel != null) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.place_outlined, size: 20, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(child: Text(order.handoverPlaceLabel!)),
                  TextButton(
                    onPressed: () => openExternal(context, Uri.parse(order.handoverLocation!.mapsLink)),
                    child: const Text('Voir'),
                  ),
                ],
              ),
            ],
            if (deliveryFlow &&
                order.isCashOnDelivery &&
                order.isAwaitingDeparture &&
                order.canCollect &&
                !order.isDeliveryFeeToSet) ...[
              const SizedBox(height: 12),
              Center(
                child: TextButton.icon(
                  onPressed: _busy ? null : _collect,
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('Le client a déjà payé ? Encaisser'),
                ),
              ),
            ],
            if (order.canCancel) ...[
              const SizedBox(height: 24),
              Center(
                child: TextButton.icon(
                  onPressed: _busy ? null : _cancel,
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  icon: const Icon(Icons.cancel_outlined),
                  label: const Text('Annuler la commande'),
                ),
              ),
            ],
          ],
        ),
        bottomNavigationBar: primary == null
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_busy)
                        const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
                      primary,
                      if (secondary != null) ...[const SizedBox(height: 8), secondary],
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

/// Message WhatsApp pour un livreur qui n'a pas encore l'appli : la commande à
/// livrer, puis l'appli à installer (obligatoire : c'est là qu'il démarre la
/// livraison, encaisse et la marque livrée).
String livreurWhatsAppMessage(
  PartnerOrder order, {
  required String shopName,
  required String currency,
  required bool hasAccount,
}) {
  final name = (order.customerName ?? '').trim();
  final phone = (order.customerPhone ?? '').trim();
  final phone2 = (order.customerPhone2 ?? '').trim();
  final address = order.displayAddress;
  final point = order.deliveryLocation;
  final notes = (order.notes ?? '').trim();
  final client = [if (name.isNotEmpty) name, if (phone.isNotEmpty) phone].join(' · ');
  final lines = <String>[
    '🛵 *Nouvelle livraison — ${shopName.trim()}*',
    'Commande ${order.reference}',
    '',
    if (client.isNotEmpty) 'Client : $client',
    if (phone2.isNotEmpty) '2ᵉ numéro : $phone2',
    if (address.isNotEmpty) 'Adresse : $address',
    if (point != null) 'Position exacte : ${point.mapsLink}',
    if (order.items.isNotEmpty) 'Articles : ${order.items.map((i) => '${i.quantity} × ${i.name}').join(' · ')}',
    // Frais pas encore fixés : un montant annoncé maintenant serait trop bas
    if (order.isDeliveryFeeToSet)
      'À encaisser : montant à confirmer, la boutique doit encore fixer les frais de livraison'
    else if (order.canCollect)
      'À encaisser : ${formatCurrency(order.balanceDue, currency)}'
          '${order.isCashOnDelivery ? ' (paiement à la livraison)' : ''}'
    else
      'Déjà payée (${formatCurrency(order.total, currency)})',
    if (notes.isNotEmpty) 'Note : $notes',
    '',
    'Pour effectuer cette livraison, installez l’appli ELM Boutique (obligatoire) :',
    AppConfig.downloadPageUrl,
    hasAccount
        ? 'Ouvrez ensuite « Espace partenaire » et connectez-vous avec votre compte livreur : la commande vous y attend.'
        : 'La boutique vous envoie votre accès livreur : connectez-vous ensuite dans « Espace partenaire ».',
  ];
  return lines.join('\n');
}

/// Livreur attribué sans l'appli : le prévenir par WhatsApp
/// Le client a donné le code ELM de son propre livreur (migration 232) : la boutique
/// lui confie la commande une fois payée et sa main levée, ou livre elle-même
class _ClientLivreurCard extends StatelessWidget {
  const _ClientLivreurCard({required this.order, required this.onAssign, required this.onDismiss});

  final PartnerOrder order;
  final VoidCallback? onAssign;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = order.clientLivreurLabel ?? 'son livreur';
    final raised = order.clientLivreurStatus == 'raised';
    final declined = order.clientLivreurStatus == 'declined';
    final String text;
    if (order.clientLivreurStatus == 'invited') {
      // Migration 233 : invité par le client, il n'a pas encore l'appli
      text = 'Il n’a pas encore l’appli : le client l’a invité. La commande lui sera proposée dès '
          'qu’il se connecte (7 jours). Vous pouvez aussi livrer avec vos livreurs.';
    } else if (declined) {
      text = '$name a refusé cette livraison. Livrez avec vos livreurs et prévenez le client.';
    } else if (!raised) {
      text = 'En attente de sa réponse. Il a été prévenu.';
    } else if (!order.isPaid) {
      text = '✋ $name est prêt à livrer. Encaissez d’abord la commande : il n’encaisse pas pour vous.';
    } else {
      text = '✋ $name est prêt à livrer. Les frais de livraison se règlent entre le client et lui.';
    }
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Le client a choisi son livreur : $name',
              style: theme.textTheme.titleSmall?.copyWith(color: scheme.onSecondaryContainer),
            ),
            const SizedBox(height: 4),
            Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer)),
            const SizedBox(height: 12),
            if (raised && order.isPaid) ...[
              FilledButton.icon(
                onPressed: onAssign,
                icon: const Text('✋'),
                label: Text('Confier à $name'),
              ),
              const SizedBox(height: 8),
            ],
            OutlinedButton(onPressed: onDismiss, child: const Text('Livrer avec mes livreurs')),
          ],
        ),
      ),
    );
  }
}

class _LivreurWithoutAppCard extends StatelessWidget {
  const _LivreurWithoutAppCard({
    required this.name,
    required this.hasAccount,
    required this.hasPhone,
    required this.onWhatsApp,
  });

  final String name;
  final bool hasAccount;
  final bool hasPhone;
  final VoidCallback? onWhatsApp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '$name n’a pas encore l’appli',
              style: theme.textTheme.titleSmall?.copyWith(color: scheme.onTertiaryContainer),
            ),
            const SizedBox(height: 4),
            Text(
              hasPhone
                  ? 'Prévenez-le par WhatsApp : il reçoit la commande et le lien pour installer l’appli, '
                      'indispensable pour effectuer la livraison.'
                  : 'Ajoutez son numéro dans « Gestion Livreurs » (site ELM) pour le prévenir par WhatsApp.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onTertiaryContainer),
            ),
            if (!hasAccount) ...[
              const SizedBox(height: 6),
              Text(
                'Il n’a pas non plus de compte livreur : invitez-le depuis le site ELM '
                '(Administration › Équipe, rôle « Livreur »).',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onTertiaryContainer),
              ),
            ],
            if (hasPhone) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: onWhatsApp,
                icon: const Icon(Icons.chat_outlined),
                label: const Text('Prévenir par WhatsApp'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Livraison : livreur attribué et mode de paiement choisi par le client
class _DeliveryInfo extends StatelessWidget {
  const _DeliveryInfo({required this.order});

  final PartnerOrder order;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.delivery_dining_outlined, size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                order.livreurName != null
                    ? 'Livreur : ${order.livreurName}'
                    : order.hasPendingClaim
                        ? '✋ ${order.claimName ?? 'Un livreur'} se charge de cette commande'
                        : 'Aucun livreur attribué',
                style: muted,
              ),
            ),
          ],
        ),
        if (order.isCashOnDelivery)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                Icon(Icons.payments_outlined, size: 18, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(child: Text('Paiement à la livraison : le livreur encaisse à la remise', style: muted)),
              ],
            ),
          ),
      ],
    );
  }
}

class _TotalLine extends StatelessWidget {
  const _TotalLine({required this.label, required this.value, this.bold = false, this.color});

  final String label;
  final String value;
  final bool bold;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontWeight: bold ? FontWeight.w700 : null,
          color: color,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(value, style: style),
        ],
      ),
    );
  }
}
