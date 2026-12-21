import 'package:flutter/material.dart';

import '../utils/format.dart';
import 'order_delivery_fee.dart';
import 'partner_models.dart';
import 'partner_widgets.dart';

/// Livraison démarrée : rappelle au client son code de livraison, sans le code lui-même
/// (ni la boutique ni le livreur ne le connaissent, migration 213). Même texte que le web
/// (departureMessage, renderer/lib/delivery-share.ts).
String departureWhatsAppMessage(PartnerOrder order, {required String shopName, required String currency}) {
  final name = (order.customerName ?? '').trim();
  final toPay = order.canCollect && !order.isDeliveryFeeToSet;
  return 'Bonjour${name.isEmpty ? '' : ' $name'}, votre commande ${order.reference} de ${shopName.trim()} est en route.'
      '${toPay ? ' Merci de préparer ${formatCurrency(order.balanceDue, currency)}.' : ''}'
      '\n\n$deliveryCodeReminder';
}

/// Seules les commandes de la boutique en ligne ont un code
bool canRemindDeliveryCode(PartnerOrder order) =>
    order.isOnline && digitsOnly(order.customerPhone ?? '').length >= 7;

/// Proposé juste après « Démarrer la livraison »
Future<void> offerDeliveryCodeReminder(
  BuildContext context,
  PartnerOrder order, {
  required String shopName,
  required String currency,
}) async {
  if (!canRemindDeliveryCode(order)) return;
  final send = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Rappeler son code au client ?'),
      content: const Text(
        'Le client donne son code de livraison une fois la commande en main. S’il a l’appli, il le reçoit '
        'en notification. Sinon, dites-lui par WhatsApp où le trouver.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Pas maintenant')),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('WhatsApp')),
      ],
    ),
  );
  if (send != true || !context.mounted) return;
  final text = departureWhatsAppMessage(order, shopName: shopName, currency: currency);
  await openExternal(
    context,
    Uri.parse('https://wa.me/${whatsAppNumber(order.customerPhone!)}?text=${Uri.encodeComponent(text)}'),
  );
}
