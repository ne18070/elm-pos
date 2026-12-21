import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../data/local_store.dart';
import '../models/boutique.dart';
import '../models/my_order.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../widgets/call_shop.dart';
import '../widgets/common.dart';
import '../widgets/delivery_code_card.dart';
import '../widgets/shop_location.dart';
import 'order_detail_screen.dart';

/// Confirmation après commande — lue via la RPC get_boutique_order(token).
class ConfirmationScreen extends StatefulWidget {
  const ConfirmationScreen({
    super.key,
    required this.token,
    required this.info,
    required this.paymentMethod,
    required this.repository,
    required this.store,
    this.ownLivreur = false,
    this.alreadySent = false,
  });

  final String token;
  final BoutiqueInfo info;
  final PaymentMethod paymentMethod;
  final BoutiqueRepository repository;
  final LocalStore store;

  /// Livreur choisi par le client : la boutique est payée avant la livraison
  final bool ownLivreur;

  /// Commande déjà reçue lors d'un envoi précédent, puis modifiée avant d'être
  /// renvoyée (migration 255) : c'est la première version que la boutique a
  final bool alreadySent;

  @override
  State<ConfirmationScreen> createState() => _ConfirmationScreenState();
}

class _ConfirmationScreenState extends State<ConfirmationScreen> {
  BoutiqueOrderDetail? _order;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final order = await widget.repository.order(widget.token);
      if (!mounted) return;
      setState(() {
        _order = order;
        if (order == null) _error = 'Commande introuvable.';
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Votre commande est bien envoyée, mais le détail n’a pas pu être chargé.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Moyen de paiement de la commande enregistrée ; celui du formulaire sinon
  PaymentMethod _payment(BoutiqueOrderDetail order) =>
      PaymentMethod.parse(order.paymentMethod) ?? widget.paymentMethod;

  bool _ownLivreur(BoutiqueOrderDetail order) => order.ownLivreur ?? widget.ownLivreur;

  /// La commande telle que « Mon espace » la montre (même statut, mêmes mots)
  MyOrder _asMyOrder(BoutiqueOrderDetail order) => MyOrder(
        id: order.id,
        token: widget.token,
        businessId: widget.info.id,
        businessName: widget.info.name,
        logoUrl: widget.info.logoUrl,
        currency: widget.info.currency,
        createdAt: DateTime.now(),
        total: order.total,
        status: order.status,
        source: 'boutique',
        deliveryType: order.deliveryType,
        deliveryStatus: order.deliveryStatus,
        deliveryCode: order.deliveryCode,
        items: [for (final i in order.items) MyOrderItem(name: i.name, quantity: i.quantity, total: i.total)],
        placedInApp: true,
        paymentMethod: order.paymentMethod ?? (widget.alreadySent ? null : widget.paymentMethod.apiValue),
        ownLivreur: _ownLivreur(order),
      );

  /// « Suivre ma commande » : son suivi remplace la confirmation (retour = la boutique).
  /// La commande gardée sur le téléphone d'abord : elle a les identifiants produit
  /// de « Commander à nouveau ».
  Future<void> _openTracking() async {
    MyOrder? saved;
    try {
      saved = (await widget.store.myOrders()).where((o) => o.token == widget.token).firstOrNull;
    } catch (_) {
      // Rien de gardé : la commande lue ici suffit
    }
    if (!mounted) return;
    final order = saved ?? (_order == null ? null : _asMyOrder(_order!));
    if (order == null) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => OrderDetailScreen(order: order, repository: widget.repository, store: widget.store),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Commande envoyée')),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final order = _order;
    if (order == null) {
      return ErrorView(
        message: _error ?? 'Commande introuvable.',
        onRetry: _load,
        secondary: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Retour à la boutique'),
        ),
      );
    }

    final theme = Theme.of(context);
    final currency = widget.info.currency;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 8),
          Icon(Icons.check_circle, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text(
            (order.customerName ?? '').isEmpty ? 'Merci !' : 'Merci ${order.customerName} !',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Text(
            '${widget.info.name} a bien reçu votre commande n° ${shortOrderId(order.id)}.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          if (widget.alreadySent) ...[
            const SizedBox(height: 16),
            const _AlreadySentNotice(),
          ],
          const SizedBox(height: 24),
          if (order.isDelivery && order.deliveryCode != null) ...[
            DeliveryCodeCard(code: order.deliveryCode!),
            const SizedBox(height: 16),
          ],
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(label: 'Statut', value: _asMyOrder(order).stageLabel),
                  _InfoRow(
                    label: 'Réception',
                    value: order.isDelivery ? 'Livraison' : 'En boutique',
                  ),
                  if (order.isDelivery && (order.deliveryAddress ?? '').isNotEmpty)
                    _InfoRow(label: 'Adresse', value: order.deliveryAddress!),
                  if ((order.customerPhone ?? '').isNotEmpty)
                    _InfoRow(label: 'Téléphone', value: order.customerPhone!),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  for (final item in order.items)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(child: Text('${item.name} × ${item.quantity}')),
                          Text(formatCurrency(item.total, currency)),
                        ],
                      ),
                    ),
                  if (order.deliveryFeePending)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(child: Text('Livraison')),
                          Text('À fixer par la boutique'),
                        ],
                      ),
                    )
                  else if (order.isDelivery && order.deliveryFee > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Expanded(child: Text('Livraison')),
                          Text(formatCurrency(order.deliveryFee, currency)),
                        ],
                      ),
                    ),
                  const Divider(height: 24),
                  Row(
                    children: [
                      Text('Total', style: theme.textTheme.titleMedium),
                      const Spacer(),
                      Text(
                        formatCurrency(order.total, currency),
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  if (order.deliveryFeePending) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Les frais de livraison s’ajouteront à ce total. Vous serez prévenu dès que la boutique '
                      'les aura fixés.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _payment(order).hint(
                  isDelivery: order.isDelivery,
                  feePending: order.deliveryFeePending,
                  ownLivreur: _ownLivreur(order),
                ),
              ),
            ),
          ),
          const SizedBox(height: 24),
          if (!order.isDelivery && widget.info.location != null) ...[
            ShopLocationButton(
              name: widget.info.name,
              point: widget.info.location!,
              address: widget.info.address,
            ),
            const SizedBox(height: 8),
          ],
          // Action principale : savoir où en est la commande, et où la retrouver
          FilledButton.icon(
            onPressed: _openTracking,
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Suivre ma commande'),
          ),
          const SizedBox(height: 6),
          Text(
            'Vous la retrouverez aussi dans « Mon espace », en haut de l’accueil.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          ShopContactButtons(phone: widget.info.phone, phone2: widget.info.phone2),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Retour à la boutique'),
          ),
        ],
      ),
    );
  }
}

class _AlreadySentNotice extends StatelessWidget {
  const _AlreadySentNotice();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: scheme.warningContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: scheme.onWarningContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Votre premier envoi était bien arrivé : voici la commande que la boutique a reçue. '
              'Vos changements faits ensuite n’y sont pas. Pour la modifier, contactez la boutique.',
              style: TextStyle(color: scheme.onWarningContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }
}
