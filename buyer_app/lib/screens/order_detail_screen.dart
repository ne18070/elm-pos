import 'dart:async';

import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/my_order.dart';
import '../models/order_problem.dart';
import '../services/app_rating.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/call_shop.dart';
import '../widgets/common.dart';
import '../widgets/delivery_code_card.dart';
import '../widgets/order_problem_widgets.dart';
import '../widgets/review_widgets.dart';
import 'boutique_screen.dart';

/// Détail d'une commande de « Mon espace ». Une commande en ligne (jeton) est relue
/// à l'ouverture (get_boutique_order) pour afficher son statut à jour.
class OrderDetailScreen extends StatefulWidget {
  const OrderDetailScreen({super.key, required this.order, required this.repository, required this.store});

  final MyOrder order;
  final BoutiqueRepository repository;
  final LocalStore store;

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  late MyOrder _order = widget.order;
  bool _refreshing = false;

  /// Indicateur de la carte d'étape : relectures demandées par le client seulement
  bool _spinner = false;

  /// Détail relu par jeton (commande en ligne) : dit si l'avis est possible / déjà donné
  BoutiqueOrderDetail? _detail;

  /// Problème signalé, motifs possibles (migration 251) ; null : pas encore lu
  OrderProblemState? _problem;

  /// Boutique de la commande : son numéro pour « Appeler » / « WhatsApp »
  BoutiqueInfo? _shop;

  /// Statut relu sans que le client tire l'écran : retour dans l'app, notification
  /// de cette commande reçue app ouverte, et chaque minute tant qu'elle est en cours
  /// (une notification peut ne jamais arriver : pas de Google Play, batterie…)
  AppLifecycleListener? _lifecycle;
  StreamSubscription<Uri>? _pushes;
  Timer? _poll;
  static const _pollEvery = Duration(minutes: 1);

  @override
  void initState() {
    super.initState();
    _refresh();
    _loadShop();
    _lifecycle = AppLifecycleListener(onResume: () => _refresh(silent: true));
    _pushes = PushService.instance.foregroundLinks.listen(_onPush);
    _poll = Timer.periodic(_pollEvery, (_) {
      final inForeground = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (inForeground && _order.isOpen) _refresh(silent: true);
    });
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _pushes?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  /// Notification reçue app ouverte : relue si elle concerne cette commande
  void _onPush(Uri link) {
    if (!link.path.startsWith('/mon-espace')) return;
    final ref = link.queryParameters['commande'];
    if (ref == null || ref == _order.token || ref == _order.id) _refresh(silent: true);
  }

  /// Numéro de la boutique : version du téléphone d'abord, puis le réseau
  Future<void> _loadShop() async {
    final id = _order.businessId;
    if (id == null) return;
    try {
      final cached = await widget.repository.cachedBoutique(id);
      if (cached != null && mounted) setState(() => _shop = cached.value);
      final fresh = await widget.repository.findBoutique(id);
      if (fresh != null && mounted) setState(() => _shop = fresh);
    } catch (_) {
      // Hors ligne : le numéro gardé, ou pas de bouton
    }
  }

  /// [silent] : relecture automatique, sans indicateur (pas de clignotement chaque minute)
  Future<void> _refresh({bool silent = false}) async {
    final token = _order.token;
    if (token == null || _refreshing) return;
    _refreshing = true;
    if (!silent) setState(() => _spinner = true);
    try {
      final problemRead = _readProblem(token);
      final detail = await widget.repository.order(token);
      final problem = await problemRead;
      if (detail == null || !mounted) return;
      final fresh = _order.mergedWith(
        MyOrder(
          id: detail.id,
          token: token,
          businessName: _order.businessName,
          currency: _order.currency,
          createdAt: _order.createdAt,
          total: detail.total,
          status: detail.status,
          source: 'boutique',
          deliveryType: detail.deliveryType,
          deliveryStatus: detail.deliveryStatus,
          deliveryCode: detail.deliveryCode,
          paymentMethod: detail.paymentMethod,
          ownLivreur: detail.ownLivreur,
          items: [
            for (final i in detail.items) MyOrderItem(name: i.name, quantity: i.quantity, total: i.total),
          ],
        ),
      );
      setState(() {
        _order = fresh;
        _detail = detail;
        if (problem != null) _problem = problem;
      });
      if (fresh.placedInApp) await widget.store.saveMyOrder(fresh);
      // Commande en ligne livrée / retirée : moment réussi pour la note de l'app,
      // après l'avis sur la boutique s'il reste à donner (_submitReview rappelle _refresh).
      final ratingKey = AppRating.orderKey(token: token, id: detail.id);
      if (fresh.isOnline && fresh.isOpen) unawaited(AppRating.noteOpen([ratingKey]));
      if (fresh.isOnline && fresh.stage == MyOrderStage.done && mounted) {
        // Problème en cours : surtout pas le moment de demander une note
        final troubled = _problem?.problem?.isActive ?? false;
        unawaited(AppRating.noteSuccess(context, ratingKey, reviewPending: detail.canReview || troubled));
      }
    } catch (_) {
      // Hors ligne : le dernier état connu reste affiché
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _spinner = false);
    }
  }

  /// null : hors ligne ou migration 251 absente, l'écran garde ce qu'il sait
  Future<OrderProblemState?> _readProblem(String token) async {
    try {
      return await widget.repository.orderProblem(token);
    } catch (_) {
      return null;
    }
  }

  Future<void> _reportProblem(OrderProblemReason reason, String? details) async {
    final state = await widget.repository.reportOrderProblem(_order.token!, reason, details);
    if (mounted) setState(() => _problem = state);
  }

  Future<void> _confirmProblem(bool solved, String? comment) async {
    final state = await widget.repository.confirmOrderProblem(_order.token!, solved: solved, comment: comment);
    if (mounted) setState(() => _problem = state);
  }

  Future<void> _submitReview(int rating, String? comment) async {
    await widget.repository.submitOrderReview(_order.token!, rating, comment);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Merci pour votre avis !')));
    await _refresh();
  }

  /// Mêmes articles dans le panier de la boutique ; elle dit ce qui n'est plus disponible
  Future<void> _reorder() async {
    final order = _order;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BoutiqueScreen(
          boutiqueId: order.businessId!,
          repository: widget.repository,
          store: widget.store,
          reorder: order.items,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final order = _order;
    return Scaffold(
      appBar: AppBar(title: Text(order.isOnline ? 'Ma commande' : 'Mon achat')),
      // Commande en cours : le suivi passe avant. « Commander à nouveau » ne devient
      // l'action principale qu'une fois la commande terminée (sinon lien en bas de page)
      bottomNavigationBar: order.canReorder && !order.isOpen
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  onPressed: _reorder,
                  icon: const Icon(Icons.replay_rounded),
                  label: const Text('Commander à nouveau'),
                ),
              ),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () => _refresh(),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Row(
              children: [
                BoutiqueLogo(url: order.logoUrl, size: 48),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(order.businessName, style: theme.textTheme.titleMedium),
                      Text(
                        '${order.kindLabel} · ${formatDateTime(order.createdAt)}',
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            OrderStageCard(
              order: order,
              refreshing: _spinner,
              payment: PaymentMethod.parse(order.paymentMethod),
              feePending: _detail?.deliveryFeePending ?? false,
            ),
            if (order.progressSteps case final steps?) ...[
              const SizedBox(height: 16),
              StepProgress(steps: steps, current: order.progressIndex),
            ],
            if (_detail?.deliveryFailedText case final failed?) ...[
              const SizedBox(height: 12),
              _DeliveryNotice(
                icon: Icons.info_outline_rounded,
                title: 'Livraison non aboutie',
                text: '$failed Contactez la boutique pour convenir d’un autre passage.',
              ),
            ] else if (_detail?.deliveryArriving ?? false) ...[
              const SizedBox(height: 12),
              const _DeliveryNotice(
                icon: Icons.delivery_dining_outlined,
                title: 'Le livreur arrive',
                text: 'Gardez votre téléphone près de vous.',
              ),
            ],
            if (order.codeToShow != null) ...[
              const SizedBox(height: 12),
              DeliveryCodeCard(code: order.codeToShow!),
            ],
            // Joindre la boutique sans quitter l'écran (livraison non aboutie, retard…)
            if ((_shop?.phone ?? _shop?.phone2 ?? '').isNotEmpty) ...[
              const SizedBox(height: 12),
              ShopContactButtons(phone: _shop!.phone, phone2: _shop!.phone2),
            ],
            if (_problem case final problem? when problem.canReport || problem.problem != null) ...[
              const SizedBox(height: 12),
              OrderProblemSection(
                state: problem,
                businessName: order.businessName,
                onReport: _reportProblem,
                onConfirm: _confirmProblem,
              ),
            ],
            const SizedBox(height: 20),
            const SectionTitle('Articles'),
            if (order.items.isEmpty)
              Text(
                order.itemCount > 0 ? '${order.itemCount} article(s)' : 'Détail indisponible.',
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              )
            else
              for (final item in order.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.quantity > 1 ? '${item.name} ×${item.quantity}' : item.name,
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                      if (item.total > 0) Text(formatCurrency(item.total, order.currency)),
                    ],
                  ),
                ),
            if (order.itemCount > order.items.fold<int>(0, (n, i) => n + i.quantity) && order.items.isNotEmpty)
              Text('…', style: theme.textTheme.bodyMedium),
            if (_detail?.deliveryFeePending ?? false)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(child: Text('Livraison', style: theme.textTheme.bodyLarge)),
                    const Text('À fixer par la boutique'),
                  ],
                ),
              )
            else if ((_detail?.deliveryFee ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(child: Text('Livraison', style: theme.textTheme.bodyLarge)),
                    Text(formatCurrency(_detail!.deliveryFee, order.currency)),
                  ],
                ),
              ),
            const Divider(height: 28),
            if (order.total != null)
              Row(
                children: [
                  Expanded(child: Text('Total', style: theme.textTheme.titleMedium)),
                  Text(
                    formatCurrency(order.total!, order.currency),
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            if (_detail?.deliveryFeePending ?? false)
              Text(
                'Les frais de livraison s’ajouteront à ce total. Vous serez prévenu dès que la boutique les aura fixés.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            if (order.canReorder && order.isOpen) ...[
              const SizedBox(height: 16),
              Center(
                child: TextButton.icon(
                  onPressed: _reorder,
                  icon: const Icon(Icons.replay_rounded),
                  label: const Text('Commander à nouveau'),
                ),
              ),
            ],
            // Avis vérifié : commande payée et remise, une seule fois
            if (_detail?.canReview ?? false) ...[
              const SizedBox(height: 24),
              ReviewForm(businessName: order.businessName, onSubmit: _submitReview),
            ] else if (_detail?.reviewRating != null) ...[
              const SizedBox(height: 24),
              ReviewThanks(rating: _detail!.reviewRating!),
            ],
          ],
        ),
      ),
    );
  }
}

class _DeliveryNotice extends StatelessWidget {
  const _DeliveryNotice({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(icon),
        title: Text(title, style: theme.textTheme.titleSmall),
        subtitle: Text(text),
      ),
    );
  }
}

/// Étape de la commande, lisible d'un coup d'œil.
class OrderStageCard extends StatelessWidget {
  const OrderStageCard({
    super.key,
    required this.order,
    this.refreshing = false,
    this.payment,
    this.feePending = false,
  });

  final MyOrder order;
  final bool refreshing;

  /// Moyen de paiement choisi à la commande : la consigne dit comment régler
  /// (Mobile Money, espèces, lien) au lieu d'une phrase générale
  final PaymentMethod? payment;

  /// Frais de livraison encore à fixer : le montant exact viendra de la boutique
  final bool feePending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (IconData icon, Color bg, Color fg, String hint) = switch (order.stage) {
      MyOrderStage.toPay => (
          Icons.schedule_rounded,
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
          order.isOutForDelivery
              ? 'Votre commande est en route : vous réglez le livreur à la remise.'
              : order.isOnline
                  // Son livreur : payée d'avance, même si le moyen choisi n'est pas connu
                  ? (payment ?? (order.ownLivreur == true ? PaymentMethod.mobileMoney : null))?.hint(
                        isDelivery: order.isDelivery,
                        feePending: feePending,
                        ownLivreur: order.ownLivreur ?? false,
                      ) ??
                      'La boutique a reçu votre commande. Vous réglez au retrait ou à la livraison.'
                  : 'Montant restant à régler en boutique.',
        ),
      MyOrderStage.toHandOver => (
          order.isDelivery ? Icons.local_shipping_outlined : Icons.storefront_outlined,
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
          !order.isDelivery
              ? 'Paiement reçu, passez la récupérer.'
              : order.isOutForDelivery
                  ? 'Paiement reçu, votre commande est en route.'
                  : 'Paiement reçu, la boutique prépare votre livraison.',
        ),
      MyOrderStage.done => (
          Icons.check_circle_outline_rounded,
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
          'Terminée. Merci pour votre achat !',
        ),
      MyOrderStage.cancelled => (
          Icons.cancel_outlined,
          scheme.errorContainer,
          scheme.onErrorContainer,
          'Cette commande n’aboutira pas. Contactez la boutique pour toute question.',
        ),
      MyOrderStage.unknown => (
          Icons.send_outlined,
          scheme.surfaceContainerHighest,
          scheme.onSurface,
          'Commande envoyée à la boutique.',
        ),
    };
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: fg, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(order.stageLabel, style: theme.textTheme.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(hint, style: theme.textTheme.bodyMedium?.copyWith(color: fg)),
              ],
            ),
          ),
          if (refreshing)
            SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: fg)),
        ],
      ),
    );
  }
}
