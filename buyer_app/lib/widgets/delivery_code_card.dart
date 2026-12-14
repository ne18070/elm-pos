import 'package:flutter/material.dart';

/// Code de livraison du client (migration 213) : il le donne au livreur une fois
/// la commande en main, ce qui prouve la remise.
class DeliveryCodeCard extends StatelessWidget {
  const DeliveryCodeCard({super.key, required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Votre code de livraison', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              code,
              // Lu chiffre par chiffre : « 0 4 7 1 », pas « quatre cent soixante et onze »
              semanticsLabel: code.split('').join(' '),
              textAlign: TextAlign.center,
              style: theme.textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: 12,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Donnez-le au livreur seulement quand vous avez votre commande en main.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
