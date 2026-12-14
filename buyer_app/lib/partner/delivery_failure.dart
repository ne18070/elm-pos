import 'package:flutter/material.dart';

import '../utils/format.dart';
import 'partner_models.dart';

/// Motifs d'une livraison non aboutie (migration 218) — mêmes textes que le web
/// (DELIVERY_FAILED_REASONS, renderer/lib/order-delivery.ts)
const deliveryFailedReasons = {
  'absent': 'Client absent',
  'unreachable': 'Client injoignable',
  'address': 'Adresse introuvable',
  'refused': 'Commande refusée par le client',
  'postponed': 'Le client veut un autre moment',
};

/// « Client absent · Le voisin dit demain » ; null si aucune tentative n'a échoué
String? deliveryFailedText(PartnerOrder order) {
  final reason = deliveryFailedReasons[order.deliveryFailedReason];
  if (reason == null) return null;
  final note = (order.deliveryFailedNote ?? '').trim();
  return note.isEmpty ? reason : '$reason · $note';
}

/// « J'arrive » à un client sans l'appli — même texte que le web (arrivingMessage,
/// renderer/lib/delivery-share.ts). Montant tu tant que les frais ne sont pas fixés.
String arrivingWhatsAppMessage(PartnerOrder order, {required String shopName, required String currency}) {
  final name = (order.customerName ?? '').trim();
  final toPay = order.canCollect && !order.isDeliveryFeeToSet;
  return 'Bonjour${name.isEmpty ? '' : ' $name'}, j’arrive avec votre commande ${order.reference} de ${shopName.trim()}.'
      '${toPay ? ' Merci de préparer ${formatCurrency(order.balanceDue, currency)}.' : ''}';
}

/// « Non livrée » : motif et précision. null si la personne referme.
Future<({String reason, String note})?> askDeliveryFailure(BuildContext context) =>
    showModalBottomSheet<({String reason, String note})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const DeliveryFailureSheet(),
    );

class DeliveryFailureSheet extends StatefulWidget {
  const DeliveryFailureSheet({super.key});

  @override
  State<DeliveryFailureSheet> createState() => _DeliveryFailureSheetState();
}

class _DeliveryFailureSheetState extends State<DeliveryFailureSheet> {
  final _note = TextEditingController();
  String? _reason;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final reason = _reason;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Commande non livrée', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Que s’est-il passé ? La boutique et le client sont prévenus du motif.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            for (final entry in deliveryFailedReasons.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                selected: reason == entry.key,
                leading: Icon(reason == entry.key ? Icons.radio_button_checked : Icons.radio_button_off),
                title: Text(entry.value),
                onTap: () => setState(() => _reason = entry.key),
              ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              maxLength: 160,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Précision pour la boutique (facultatif)',
                hintText: 'Ex : repasser demain après 17 h',
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed:
                  reason == null ? null : () => Navigator.of(context).pop((reason: reason, note: _note.text.trim())),
              child: const Text('Signaler à la boutique'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Côté boutique : pourquoi la livraison n'a pas abouti et quoi faire
class DeliveryFailedCard extends StatelessWidget {
  const DeliveryFailedCard({super.key, required this.order});

  final PartnerOrder order;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onErrorContainer;
    final count = order.deliveryFailedCount;
    final at = order.deliveryFailedAt;
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              deliveryFailedText(order) ?? 'Commande non livrée',
              style: theme.textTheme.titleSmall?.copyWith(color: color),
            ),
            const SizedBox(height: 4),
            Text(
              [
                if (at != null) formatDateTime(at),
                if (count > 1) '$count tentatives sans succès',
              ].join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
            const SizedBox(height: 8),
            Text(
              'Voyez avec le client, puis relancez la livraison, changez de livreur ou annulez la commande.',
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
          ],
        ),
      ),
    );
  }
}
