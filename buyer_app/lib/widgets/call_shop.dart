import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/format.dart';
import 'open_external.dart';

/// Appelle la boutique : directement si elle n'a qu'un numéro, sinon le client choisit.
Future<void> callShop(BuildContext context, String? phone, String? phone2) async {
  final numbers = [phone, phone2].whereType<String>().where((p) => p.trim().isNotEmpty).toList();
  if (numbers.isEmpty) return;
  final chosen = numbers.length == 1
      ? numbers.first
      : await showModalBottomSheet<String>(
          context: context,
          builder: (sheet) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text('Appeler la boutique', style: Theme.of(sheet).textTheme.titleLarge),
                ),
                for (final number in numbers)
                  ListTile(
                    leading: const Icon(Icons.call_outlined),
                    title: Text(number),
                    onTap: () => Navigator.of(sheet).pop(number),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
  if (chosen != null && context.mounted) await openExternal(context, Uri(scheme: 'tel', path: chosen.replaceAll(' ', '')));
}

/// Ouvre une discussion WhatsApp avec la boutique (numéro local complété de +221)
Future<void> whatsAppShop(BuildContext context, String phone) async {
  final messenger = ScaffoldMessenger.of(context);
  final opened = await launchUrl(
    Uri.parse('https://wa.me/${whatsAppNumber(phone)}'),
    mode: LaunchMode.externalApplication,
  ).catchError((Object _) => false);
  if (!opened) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Impossible d’ouvrir WhatsApp sur ce téléphone.')));
  }
}

/// « Appeler » et « WhatsApp » côte à côte ; rien si la boutique n'a pas de numéro
class ShopContactButtons extends StatelessWidget {
  const ShopContactButtons({super.key, required this.phone, this.phone2});

  final String? phone;
  final String? phone2;

  @override
  Widget build(BuildContext context) {
    final main = [phone, phone2].whereType<String>().where((p) => p.trim().isNotEmpty).firstOrNull;
    if (main == null) return const SizedBox.shrink();
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => callShop(context, phone, phone2),
            icon: const Icon(Icons.call_outlined, size: 18),
            label: const Text('Appeler'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => whatsAppShop(context, main),
            icon: const Icon(Icons.chat_outlined, size: 18),
            label: const Text('WhatsApp'),
          ),
        ),
      ],
    );
  }
}
