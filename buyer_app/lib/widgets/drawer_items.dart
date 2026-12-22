import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Éléments communs des menus latéraux (client et espace partenaire)

/// Titre d'un groupe d'entrées : « COMPTE », « PARAMÈTRES », « AIDE »
class DrawerGroupTitle extends StatelessWidget {
  const DrawerGroupTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          letterSpacing: 1.1,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class DrawerItem extends StatelessWidget {
  const DrawerItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.color,
    this.badge = 0,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final Color? color;
  final int badge;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: Icon(icon, color: color),
      title: Text(label, style: color == null ? null : TextStyle(color: color)),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: badge > 0 ? Badge(label: Text(badge > 99 ? '99+' : '$badge')) : null,
      onTap: onTap,
    );
  }
}

/// Initiales de l'avatar : « Awa Diop » → « AD », « moussa » → « M »
String drawerInitials(String name) {
  final parts = name.trim().split(RegExp(r'[\s._-]+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  final first = parts.first.characters.first;
  final second = parts.length > 1 ? parts[1].characters.first : '';
  return (first + second).toUpperCase();
}

/// « ELM Boutique · version 1.4.2 », en fin de menu : ce que le client lit au support
/// ou compare avec la page de téléchargement. Le nom de version seulement, pas le
/// numéro de build : les APK par architecture le préfixent (arm64 : 2000 + build).
class AppVersionLabel extends StatelessWidget {
  const AppVersionLabel({super.key});

  static Future<String?>? _version;

  /// Lu une fois par lancement ; null si illisible (rien n'est affiché)
  static Future<String?> _read() => _version ??= PackageInfo.fromPlatform()
      .then<String?>((p) => p.version.trim().isEmpty ? null : p.version.trim())
      .catchError((Object _) => null);

  @visibleForTesting
  static void resetForTest() => _version = null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<String?>(
      future: _read(),
      builder: (context, snapshot) {
        final version = snapshot.data;
        if (version == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Text(
            'ELM Boutique · version $version',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        );
      },
    );
  }
}
