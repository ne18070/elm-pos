import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/tracking.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../utils/product_thumbnail.dart';

/// Logo d'une boutique avec repli sur une icône si absent ou introuvable.
class BoutiqueLogo extends StatelessWidget {
  const BoutiqueLogo({super.key, required this.url, this.size = 44});

  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(size * 0.22);
    // Repli : monogramme marine, comme une enseigne sans logo
    final fallback = Container(
      color: scheme.secondaryContainer,
      alignment: Alignment.center,
      child: Icon(Icons.storefront_rounded, color: scheme.onSecondaryContainer, size: size * 0.48),
    );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: radius,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: url == null || url!.isEmpty
            ? fallback
            : Padding(
                padding: EdgeInsets.all(size * 0.06),
                child: CachedNetworkImage(
                  imageUrl: url!,
                  fit: BoxFit.contain,
                  // Décodé à la taille affichée : moins de mémoire sur les petits téléphones
                  memCacheWidth: (size * 3).round(),
                  placeholder: (_, __) => const SizedBox.shrink(),
                  errorWidget: (_, __, ___) => fallback,
                ),
              ),
      ),
    );
  }
}

/// Image produit avec placeholder pendant le chargement et en cas d'erreur.
class ProductImage extends StatelessWidget {
  const ProductImage({super.key, required this.url}) : zoomable = false;

  /// Photo entière, à agrandir du bout des doigts : décodée deux fois plus grande que
  /// sa place pour rester nette
  const ProductImage.zoomable({super.key, required this.url}) : zoomable = true;

  final String? url;
  final bool zoomable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      color: scheme.surfaceContainer,
      alignment: Alignment.center,
      child: Icon(Icons.image_outlined, color: scheme.outline, size: 32),
    );
    if (url == null || url!.isEmpty) return placeholder;
    // Cache disque : une image déjà vue ne se retélécharge pas (data mobile) et
    // s'affiche hors ligne
    return LayoutBuilder(
      builder: (context, constraints) {
        final ratio = MediaQuery.devicePixelRatioOf(context);
        final width =
            constraints.maxWidth.isFinite ? (constraints.maxWidth * ratio * (zoomable ? 2 : 1)).round() : null;
        Widget full() => CachedNetworkImage(
              imageUrl: url!,
              fit: zoomable ? BoxFit.contain : BoxFit.cover,
              memCacheWidth: width,
              fadeInDuration: const Duration(milliseconds: 150),
              placeholder: (_, __) => placeholder,
              errorWidget: (_, __, ___) => placeholder,
            );
        // Listes et grilles : la miniature suffit (quelques dizaines de Ko au lieu de la
        // photo entière). Fiche produit, zoom : la photo entière.
        final thumb = zoomable || width == null || width > productThumbWidth ? null : productThumbUrl(url!);
        if (thumb == null || _missingThumbs.contains(thumb)) return full();
        return CachedNetworkImage(
          imageUrl: thumb,
          fit: BoxFit.cover,
          memCacheWidth: width,
          fadeInDuration: const Duration(milliseconds: 150),
          placeholder: (_, __) => placeholder,
          // Photo envoyée avant les miniatures : la photo entière, sans redemander la
          // miniature absente pendant ce lancement
          errorWidget: (_, __, ___) {
            _missingThumbs.add(thumb);
            return full();
          },
        );
      },
    );
  }

  static final _missingThumbs = <String>{};
}

/// État d'erreur plein écran : dit ce qui s'est passé et propose une action.
class ErrorView extends StatelessWidget {
  const ErrorView({super.key, required this.message, this.onRetry, this.secondary});

  final String message;
  final VoidCallback? onRetry;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
            const SizedBox(height: 24),
            if (onRetry != null)
              FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
            if (secondary != null) ...[const SizedBox(height: 8), secondary!],
          ],
        ),
      ),
    );
  }
}

/// Titre de section en casse normale : il nomme le bloc, sans le décorer.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(child: Text(text, style: theme.textTheme.titleMedium)),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// Catégorie affichée dans l'en-tête d'une vitrine : un tap filtre la liste.
class ShopActivity {
  const ShopActivity({required this.id, required this.label});

  final String id;
  final String label;
}

/// En-tête d'une vitrine (produits ou prestations) : logo, nom, ce que fait
/// l'établissement (ses catégories principales, cliquables), puis adresse et nombre d'articles.
class ShopIdentity extends StatelessWidget {
  const ShopIdentity({
    super.key,
    required this.name,
    required this.logoUrl,
    required this.activity,
    required this.details,
    this.description,
    this.selectedId,
    this.onSelected,
    this.rating,
  });

  final String name;
  final String? logoUrl;

  /// Note des avis clients (ReviewSummaryLine), sous le nom
  final Widget? rating;

  /// Catégories principales — rien n'est affiché si la liste est vide
  final List<ShopActivity> activity;

  /// Lignes secondaires : adresse, « 12 produits »…
  final List<String> details;

  /// Présentation de l'établissement, sous l'identité
  final String? description;

  /// Catégorie filtrée en ce moment ; un nouveau tap sur elle retire le filtre (null)
  final String? selectedId;
  final ValueChanged<String?>? onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            BoutiqueLogo(url: logoUrl, size: 64),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: theme.textTheme.headlineSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (rating != null) rating!,
                  if (details.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(details.join('\n'), style: theme.textTheme.bodySmall),
                  ],
                ],
              ),
            ),
          ],
        ),
        if ((description ?? '').isNotEmpty) ...[
          const SizedBox(height: 12),
          _ExpandableText(description!),
        ],
        if (activity.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final a in activity)
                ActionChip(
                  avatar: Icon(
                    a.id == selectedId ? Icons.check_rounded : Icons.sell_outlined,
                    size: 16,
                    color: a.id == selectedId ? scheme.onPrimary : scheme.primary,
                  ),
                  label: Text(a.label),
                  labelStyle: theme.textTheme.labelLarge?.copyWith(
                    color: a.id == selectedId ? scheme.onPrimary : scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                  backgroundColor: a.id == selectedId ? scheme.primary : scheme.primaryContainer.withValues(alpha: 0.35),
                  side: BorderSide(color: a.id == selectedId ? scheme.primary : scheme.primary.withValues(alpha: 0.3)),
                  tooltip: a.id == selectedId ? 'Voir tout' : 'Voir « ${a.label} »',
                  onPressed: onSelected == null ? null : () => onSelected!(a.id == selectedId ? null : a.id),
                ),
            ],
          ),
        ],
      ],
    );
  }
}


/// Texte long replié sur 3 lignes, « Voir plus » pour tout lire.
class _ExpandableText extends StatefulWidget {
  const _ExpandableText(this.text);

  final String text;

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(height: 1.4);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              style: style,
              maxLines: _expanded ? null : 3,
              overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
            ),
            if (overflows)
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? 'Voir moins' : 'Voir plus'),
              ),
          ],
        );
      },
    );
  }
}

/// L'établissement ne prend plus de demandes en ligne (migration 253) : dit avant que le
/// client remplisse son panier, sans dire pourquoi.
class ShopClosedBanner extends StatelessWidget {
  const ShopClosedBanner({super.key});

  static const message = 'Pas de demandes en ligne pour le moment. Contactez l’établissement directement.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.warningContainer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(Icons.storefront_outlined, size: 20, color: scheme.onWarningContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(message, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onWarningContainer)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Contenu affiché depuis le téléphone faute de réseau : dit de quand il date et que
/// la commande vérifiera prix et stock.
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({super.key, required this.savedAt, this.onRetry, this.detail});

  final DateTime savedAt;
  final VoidCallback? onRetry;

  /// Précision propre à l'écran (ex. « Prix et stock vérifiés à la commande. »)
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded, size: 20, color: scheme.onSecondaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Hors ligne · version du ${formatDateTime(savedAt)}.'
                '${detail == null ? '' : ' $detail'}',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ),
      ),
    );
  }
}

/// Statut d'une réparation / demande de service (attente, en cours, terminé, payé,
/// annulé), mêmes couleurs dans « Mon espace » et sur l'écran de suivi.
class ServiceStatusBadge extends StatelessWidget {
  const ServiceStatusBadge({super.key, required this.status, required this.label});

  final ServiceStatus status;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (status) {
      ServiceStatus.termine || ServiceStatus.paye => (scheme.successContainer, scheme.onSuccessContainer),
      ServiceStatus.annule => (scheme.errorContainer, scheme.onErrorContainer),
      ServiceStatus.enCours => (scheme.primaryContainer, scheme.onPrimaryContainer),
      _ => (scheme.warningContainer, scheme.onWarningContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(999)),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: foreground, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Frise d'étapes (réparation : attente → payé ; livraison : reçue → livrée).
/// [current] : index de l'étape atteinte, -1 si aucune.
class StepProgress extends StatelessWidget {
  const StepProgress({super.key, required this.steps, required this.current});

  final List<String> steps;
  final int current;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: current < 0 ? null : 'Étape ${current + 1} sur ${steps.length} : ${steps[current]}',
      excludeSemantics: current >= 0,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, step) in steps.indexed)
            Expanded(
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: index <= current ? scheme.primary : scheme.surfaceContainerHighest,
                    child: Icon(
                      index < current ? Icons.check : Icons.circle,
                      size: index < current ? 16 : 8,
                      color: index <= current ? scheme.onPrimary : scheme.outline,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    step,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          fontWeight: index == current ? FontWeight.w700 : FontWeight.w400,
                        ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Chargement d'une liste : des lignes grises à la place des éléments, comme
/// l'annuaire, plutôt qu'une roue au milieu d'un écran vide. [inline] : dans une
/// liste qui défile déjà (sous un en-tête), sans défilement propre.
class ListSkeleton extends StatelessWidget {
  const ListSkeleton({super.key, this.count = 5, this.padding = const EdgeInsets.all(16), this.inline = false});

  final int count;
  final EdgeInsetsGeometry padding;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.surfaceContainerHighest;
    Widget bar(double widthFactor, double height) => FractionallySizedBox(
          widthFactor: widthFactor,
          alignment: Alignment.centerLeft,
          child: Container(
            height: height,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
          ),
        );
    final rows = Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Longueurs variées : ressemble à une vraie liste
                        bar(i.isEven ? 0.6 : 0.45, 13),
                        const SizedBox(height: 8),
                        bar(i.isEven ? 0.35 : 0.5, 10),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    return Semantics(
      label: 'Chargement',
      child: ExcludeSemantics(
        child: inline
            ? rows
            : SingleChildScrollView(physics: const NeverScrollableScrollPhysics(), child: rows),
      ),
    );
  }
}
