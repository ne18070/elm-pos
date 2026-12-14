import 'package:flutter/material.dart';

/// Proposé au livreur dans « Mes livraisons » : enregistrer où il est quand il touche
/// « Livrée » (migration 215). Il choisit ici, au calme — jamais de demande de
/// permission devant le client.
class HandoverLocationCard extends StatelessWidget {
  const HandoverLocationCard({super.key, required this.busy, required this.onAccept, required this.onDecline});

  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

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
            Text('Montrez que vous étiez sur place', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Votre position est enregistrée au moment où vous touchez « Livrée », jamais pendant le trajet. '
              'La boutique et ELM la voient : elle vous aide si un client dit n’avoir rien reçu.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: busy ? null : onAccept,
              icon: const Icon(Icons.my_location_rounded),
              label: const Text('Activer'),
            ),
            TextButton(onPressed: busy ? null : onDecline, child: const Text('Non merci')),
          ],
        ),
      ),
    );
  }
}
