import 'package:flutter/material.dart';

import '../utils/format.dart';
import 'partner_models.dart';

/// Message WhatsApp au client qui n'a pas l'appli — même texte que le web
/// (deliveryFeeMessage, renderer/lib/delivery-share.ts)
String deliveryFeeWhatsAppMessage(PartnerOrder order, {required String shopName, required String currency}) {
  final name = (order.customerName ?? '').trim();
  final fee = order.deliveryFee > 0
      ? 'les frais de livraison sont de ${formatCurrency(order.deliveryFee, currency)}'
      : 'la livraison est offerte';
  return 'Bonjour${name.isEmpty ? '' : ' $name'}, pour votre commande ${order.reference} chez ${shopName.trim()}, '
      '$fee. Total à payer : ${formatCurrency(order.total, currency)}.\n\n$deliveryCodeReminder';
}

/// La boutique ne connaît jamais le code (migration 213) : on dit seulement au client
/// où le trouver. Même texte que le web (DELIVERY_CODE_REMINDER, delivery-share.ts).
const deliveryCodeReminder = 'À la livraison, donnez au livreur votre code de livraison (4 chiffres) : '
    'il est sur la page de confirmation de votre commande, ou dans l’appli ELM Boutique, « Mon espace ».';

/// Frais « à voir avec la boutique » : à fixer avant d'encaisser (migration 217)
class DeliveryFeeToSetCard extends StatelessWidget {
  const DeliveryFeeToSetCard({super.key, required this.onSet});

  final VoidCallback? onSet;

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
              'Frais de livraison à fixer',
              style: theme.textTheme.titleSmall?.copyWith(color: scheme.onTertiaryContainer),
            ),
            const SizedBox(height: 4),
            Text(
              'Le client a commandé sans connaître les frais. Fixez-les avant d’encaisser : '
              'ils s’ajoutent au total.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onTertiaryContainer),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onSet,
              icon: const Icon(Icons.local_shipping_outlined),
              label: const Text('Fixer les frais'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Saisie des frais, avec le nouveau total. Pop le montant, ou null.
class DeliveryFeeDialog extends StatefulWidget {
  const DeliveryFeeDialog({super.key, required this.order, required this.currency});

  final PartnerOrder order;
  final String currency;

  @override
  State<DeliveryFeeDialog> createState() => _DeliveryFeeDialogState();
}

class _DeliveryFeeDialogState extends State<DeliveryFeeDialog> {
  late final _amount = TextEditingController(
    text: widget.order.isDeliveryFeeToSet ? '' : amountInput(widget.order.deliveryFee),
  );

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  double? get _fee {
    final fee = parseAmount(_amount.text);
    return fee == null || fee < 0 ? null : fee;
  }

  /// Montant annoncé au client en commandant : il peut seulement baisser
  bool get _tooHigh => !widget.order.deliveryFeeOpen && (_fee ?? 0) > widget.order.deliveryFee;

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final fee = _fee;
    final valid = fee != null && !_tooHigh;
    void submit() => Navigator.of(context).pop(fee);
    return AlertDialog(
      title: const Text('Frais de livraison'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Montant',
                hintText: 'Ex : 1500',
                suffixText: currencyLabel(widget.currency),
                helperText: order.deliveryFeeOpen
                    ? '0 = livraison offerte'
                    : 'Le client a commandé avec ces frais : vous pouvez seulement les baisser.',
                helperMaxLines: 3,
                errorText: _tooHigh
                    ? 'Au plus ${formatCurrency(order.deliveryFee, widget.currency)}, annoncés au client.'
                    : null,
                errorMaxLines: 3,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (valid) submit();
              },
            ),
            if (valid) ...[
              const SizedBox(height: 12),
              Text(
                'Nouveau total : ${formatCurrency(order.total - order.deliveryFee + fee, widget.currency)}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annuler')),
        FilledButton(onPressed: valid ? submit : null, child: const Text('Enregistrer')),
      ],
    );
  }
}
