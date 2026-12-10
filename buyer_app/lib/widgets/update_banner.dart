import 'package:flutter/material.dart';

import '../services/update_service.dart';

/// Nouvelle version disponible, en haut d'un menu latéral (client ou espace
/// partenaire). Reste visible après « Plus tard » dans la fenêtre de mise à
/// jour : la fenêtre ne revient que 24 h après, la bannière permet de
/// l'installer quand on veut. Rien quand l'app est à jour.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  /// Ferme le menu puis lance la mise à jour depuis l'écran qui le porte : le
  /// contexte du menu n'existe plus une fois fermé, celui du Scaffold reste
  void _update(BuildContext context) {
    final scaffold = Scaffold.of(context);
    final host = scaffold.context;
    scaffold.closeDrawer();
    UpdateService.installAvailable(host);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AvailableUpdate?>(
      valueListenable: UpdateService.available,
      builder: (context, update, _) {
        if (update == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final ready = update.kind == UpdateKind.playReady;
        final title = ready
            ? 'Mise à jour prête'
            : update.version == null
                ? 'Nouvelle version disponible'
                : 'Version ${update.version} disponible';
        final detail = ready
            ? 'Redémarrez l’app pour l’utiliser.'
            : 'Vos boutiques et vos suivis sont conservés'
                '${update.sizeLabel == null ? '' : ' · ${update.sizeLabel}'}.';
        return Card(
          margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          elevation: 0,
          color: scheme.tertiaryContainer,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.system_update_rounded, size: 22, color: scheme.onTertiaryContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: theme.textTheme.titleSmall?.copyWith(color: scheme.onTertiaryContainer),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onTertiaryContainer.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => _update(context),
                    style: TextButton.styleFrom(foregroundColor: scheme.onTertiaryContainer),
                    child: Text(ready ? 'Redémarrer' : 'Mettre à jour'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
