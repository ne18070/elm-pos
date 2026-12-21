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
import '../widgets/form_feedback.dart';
import '../widgets/shop_location.dart';
import 'order_detail_screen.dart';

/// Confirmation après commande. Ce que le téléphone sait déjà s'affiche tout de suite,
/// comment régler en premier ; le détail enregistré par la boutique (numéro, code de
/// livraison…) s'y ajoute une fois lu avec le jeton. La commande est envoyée : sans
/// réseau, l'écran reste une confirmation, et « Suivre ma commande » marche toujours.
class ConfirmationScreen extends StatefulWidget {
  const ConfirmationScreen({
    super.key,
    required this.order,
    required this.customerName,
    required this.info,
    required this.repository,
    required this.store,
    this.alreadySent = false,
  });

  /// La commande telle qu'envoyée, avec son jeton
  final MyOrder order;
  final String customerName;
  final BoutiqueInfo info;
  final BoutiqueRepository repository;
  final LocalStore store;

  /// Commande déjà reçue lors d'un envoi précédent, puis modifiée avant d'être
  /// renvoyée (migration 255) : c'est la première version que la boutique a. [order]
  /// est alors sans montant, articles ni moyen de paiement, lus dans le détail.
  final bool alreadySent;

  @override
  State<ConfirmationScreen> createState() => _ConfirmationScreenState();
}

class _ConfirmationScreenState extends State<ConfirmationScreen> {
  /// null : pas encore lu, ou pas de réseau
  BoutiqueOrderDetail? _detail;
  bool _loading = true;

  MyOrder get _order => _detail == null ? widget.order : widget.order.withDetail(_detail!);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    BoutiqueOrderDetail? detail;
    try {
      detail = await widget.repository.order(widget.order.token!);
    } catch (_) {
      // Dit à l'écran, avec « Réessayer »
    }
    if (!mounted) return;
    setState(() {
      _detail = detail;
      _loading = false;
    });
    if (detail == null) return;
    try {
      // Code de livraison lisible sans réseau quand le livreur est à la porte, même si
      // le client n'a jamais ouvert le suivi
      await widget.store.saveMyOrder(_order);
    } catch (_) {
      // Gardée à l'ouverture du suivi
    }
  }

  /// Son suivi remplace la confirmation (retour = la boutique) et relit la commande
  void _openTracking() {
    final order = _order;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => OrderDetailScreen(order: order, repository: widget.repository, store: widget.store),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Commande envoyée')),
      bottomNavigationBar: SubmitBar(
        button: FilledButton.icon(
          onPressed: _openTracking,
          icon: const Icon(Icons.receipt_long_outlined),
          label: const Text('Suivre ma commande'),
        ),
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final info = widget.info;
    final detail = _detail;
    final order = _order;
    final method = PaymentMethod.parse(order.paymentMethod);
    // Rien à régler si la première version, déjà reçue, a été payée ou annulée depuis
    final toPay = method != null && order.deliveryType != null && order.stage == MyOrderStage.toPay;
    // La consigne dit de contacter la boutique pour savoir où payer
    final contactToPay = toPay && order.ownLivreur == true && method != PaymentMethod.paymentLink;
    final isPickup = order.deliveryType == DeliveryType.pickup.apiValue;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SizedBox(height: 4),
        Icon(Icons.check_circle, size: 56, color: theme.colorScheme.primary),
        const SizedBox(height: 10),
        // Rien au-dessus de la consigne ne change quand le détail arrive : elle ne bouge
        // pas pendant que le client la lit
        Text(
          'Merci ${widget.customerName} !',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 4),
        Text(
          '${info.name} a bien reçu votre commande.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 20),
        if (widget.alreadySent) ...[
          const _AlreadySentNotice(),
          const SizedBox(height: 16),
        ],
        if (toPay) ...[
          _PaymentCard(order: order, method: method, feePending: detail?.deliveryFeePending ?? false),
          const SizedBox(height: 12),
        ],
        if (contactToPay) ...[
          ShopContactButtons(phone: info.phone, phone2: info.phone2),
          const SizedBox(height: 12),
        ],
        if (isPickup && info.location != null) ...[
          ShopLocationButton(name: info.name, point: info.location!, address: info.address),
          const SizedBox(height: 12),
        ],
        if (detail != null)
          ..._recap(theme, order, detail)
        else if (_loading)
          const ListSkeleton(count: 2, padding: EdgeInsets.zero, inline: true)
        else
          _DetailUnavailable(isDelivery: order.isDelivery, onRetry: _load),
        const SizedBox(height: 20),
        Text(
          'Vous la retrouverez aussi dans « Mon espace », en haut de l’accueil.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
        if (!contactToPay) ...[
          const SizedBox(height: 12),
          ShopContactButtons(phone: info.phone, phone2: info.phone2),
        ],
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Retour à la boutique'),
        ),
      ],
    );
  }

  /// Code de livraison, puis ce que la boutique a enregistré
  List<Widget> _recap(ThemeData theme, MyOrder order, BoutiqueOrderDetail detail) {
    final currency = order.currency;
    return [
      if (order.codeToShow case final code?) ...[
        DeliveryCodeCard(code: code),
        const SizedBox(height: 12),
      ],
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _InfoRow(label: 'Commande', value: 'n° ${shortOrderId(detail.id)}'),
              _InfoRow(label: 'Statut', value: order.stageLabel),
              _InfoRow(label: 'Réception', value: order.isDelivery ? 'Livraison' : 'En boutique'),
              if (order.isDelivery && (detail.deliveryAddress ?? '').isNotEmpty)
                _InfoRow(label: 'Adresse', value: detail.deliveryAddress!),
              if ((detail.customerPhone ?? '').isNotEmpty)
                _InfoRow(label: 'Téléphone', value: detail.customerPhone!),
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              for (final item in detail.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text('${item.name} × ${item.quantity}')),
                      Text(formatCurrency(item.total, currency)),
                    ],
                  ),
                ),
              if (detail.deliveryFeePending)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text('Livraison')),
                      Text('À fixer par la boutique'),
                    ],
                  ),
                )
              else if (order.isDelivery && detail.deliveryFee > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      const Expanded(child: Text('Livraison')),
                      Text(formatCurrency(detail.deliveryFee, currency)),
                    ],
                  ),
                ),
              const Divider(height: 24),
              // Texte agrandi et gros montant : le total passe à la ligne
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  children: [
                    Text('Total', style: theme.textTheme.titleMedium),
                    Text(
                      formatCurrency(detail.total, currency),
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
              if (detail.deliveryFeePending) ...[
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
    ];
  }
}

/// Quand, combien et comment régler : la suite que le client doit connaître.
class _PaymentCard extends StatelessWidget {
  const _PaymentCard({required this.order, required this.method, required this.feePending});

  final MyOrder order;
  final PaymentMethod method;

  /// Frais de livraison encore à fixer : ils s'ajouteront au montant
  final bool feePending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSecondaryContainer;
    final ownLivreur = order.ownLivreur ?? false;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            method.title(isDelivery: order.isDelivery, ownLivreur: ownLivreur),
            style: theme.textTheme.titleMedium?.copyWith(color: color),
          ),
          if (order.total case final total?) ...[
            const SizedBox(height: 4),
            Text(
              '${formatCurrency(total, order.currency)}${feePending ? ' + livraison' : ''}',
              style: theme.textTheme.headlineSmall?.copyWith(
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            method.hint(isDelivery: order.isDelivery, feePending: feePending, ownLivreur: ownLivreur),
            style: theme.textTheme.bodyMedium?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

/// Détail pas encore lisible (réseau) : la commande, elle, est bien envoyée.
class _DetailUnavailable extends StatelessWidget {
  const _DetailUnavailable({required this.isDelivery, required this.onRetry});

  final bool isDelivery;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.wifi_off_rounded, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Le détail de la commande n’a pas pu être chargé. Vérifiez votre connexion, puis réessayez'
                    '${isDelivery ? ' pour voir votre code de livraison' : ''}.',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ),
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
