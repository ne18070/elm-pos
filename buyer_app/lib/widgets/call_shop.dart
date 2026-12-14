import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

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
  if (chosen != null) await launchUrl(Uri(scheme: 'tel', path: chosen.replaceAll(' ', '')));
}
