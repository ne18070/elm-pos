import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../models/review.dart';
import '../screens/reviews_screen.dart';

/// Couleur des étoiles (lisible en clair comme en sombre)
Color starColor(BuildContext context) => Colors.amber.shade700;

/// Étoiles d'une note (demi-étoile pour une moyenne).
class RatingStars extends StatelessWidget {
  const RatingStars({super.key, required this.rating, this.size = 16});

  final double rating;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = starColor(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var star = 1; star <= 5; star++)
          Icon(
            rating >= star
                ? Icons.star_rounded
                : rating >= star - 0.5
                    ? Icons.star_half_rounded
                    : Icons.star_outline_rounded,
            size: size,
            color: color,
          ),
      ],
    );
  }
}

/// « ★ 4,6 · 23 avis › » sous le nom d'une boutique : ouvre la liste des avis.
/// Affiche d'abord la dernière valeur connue (cache), puis celle du serveur ;
/// rien en cas d'échec (ce n'est pas l'essentiel de la page).
class ReviewSummaryLine extends StatefulWidget {
  const ReviewSummaryLine({
    super.key,
    required this.repository,
    required this.businessId,
    required this.businessName,
  });

  final BoutiqueRepository repository;
  final String businessId;
  final String businessName;

  @override
  State<ReviewSummaryLine> createState() => _ReviewSummaryLineState();
}

class _ReviewSummaryLineState extends State<ReviewSummaryLine> {
  ReviewSummary? _summary;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ReviewSummaryLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId) _load();
  }

  Future<void> _load() async {
    final cached = await widget.repository.cachedReviewSummary(widget.businessId);
    if (cached != null && mounted) setState(() => _summary = cached);
    try {
      final fresh = await widget.repository.reviewSummary(widget.businessId);
      if (mounted) setState(() => _summary = fresh);
    } catch (_) {
      // Hors ligne ou migration 192 absente : la page reste sans note
    }
  }

  Future<void> _open() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReviewsScreen(
          repository: widget.repository,
          businessId: widget.businessId,
          businessName: widget.businessName,
          initialSummary: _summary,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    if (summary == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    if (summary.isEmpty) {
      return Text(
        'Pas encore d’avis',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
    }
    return InkWell(
      onTap: _open,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        // Zone de toucher confortable sans décaler la mise en page
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.star_rounded, size: 18, color: starColor(context)),
            const SizedBox(width: 4),
            Text(
              formatRating(summary.average!),
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            Text(
              ' · ${summary.count} avis',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: theme.colorScheme.primary),
          ],
        ),
      ),
    );
  }
}

/// Formulaire d'avis (après une commande reçue ou une prestation terminée).
/// Dit clairement que l'avis sera public et sous quelle signature.
class ReviewForm extends StatefulWidget {
  const ReviewForm({super.key, required this.businessName, required this.onSubmit, this.title = 'Votre avis'});

  final String businessName;
  final String title;

  /// Lève [ReviewException] pour un refus lisible (message affiché tel quel)
  final Future<void> Function(int rating, String? comment) onSubmit;

  @override
  State<ReviewForm> createState() => _ReviewFormState();
}

class _ReviewFormState extends State<ReviewForm> {
  final _comment = TextEditingController();
  int _rating = 0;
  bool _sending = false;

  static const _labels = {
    1: 'Très déçu',
    2: 'Déçu',
    3: 'Correct',
    4: 'Bien',
    5: 'Excellent',
  };

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _sending = true);
    try {
      await widget.onSubmit(_rating, _comment.text.trim().isEmpty ? null : _comment.text.trim());
    } on ReviewException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Votre avis n’a pas pu être envoyé. Vérifiez la connexion et réessayez.')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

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
            Text(widget.title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 2),
            Text(
              'Comment cela s’est-il passé chez ${widget.businessName} ?',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    tooltip: '$star sur 5 · ${_labels[star]}',
                    onPressed: _sending ? null : () => setState(() => _rating = star),
                    icon: Icon(
                      star <= _rating ? Icons.star_rounded : Icons.star_outline_rounded,
                      color: starColor(context),
                      size: 36,
                    ),
                  ),
              ],
            ),
            SizedBox(
              height: 20,
              child: Text(
                _rating == 0 ? '' : _labels[_rating]!,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _comment,
              maxLines: 3,
              maxLength: 500,
              enabled: !_sending,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Commentaire (facultatif)',
                hintText: 'Accueil, qualité, délai…',
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.public_rounded, size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Votre note et votre commentaire seront visibles sur la page de la boutique, '
                    'signés de votre prénom et de l’initiale de votre nom. Jamais votre numéro.',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _rating == 0 || _sending ? null : _send,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: _sending
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Publier mon avis'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Avis déjà donné : rappel discret
class ReviewThanks extends StatelessWidget {
  const ReviewThanks({super.key, required this.rating});

  final int rating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('Merci pour votre avis', style: theme.textTheme.bodyMedium),
        const SizedBox(width: 8),
        RatingStars(rating: rating.toDouble()),
      ],
    );
  }
}

/// Réponse publique de l'établissement, sous l'avis (migration 193)
class ReviewReplyBox extends StatelessWidget {
  const ReviewReplyBox({super.key, required this.businessName, required this.reply, this.repliedAt});

  final String businessName;
  final String reply;
  final DateTime? repliedAt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.storefront_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Réponse de $businessName'
                  '${repliedAt == null ? '' : ' · ${formatReviewDate(repliedAt!)}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(reply, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
        ],
      ),
    );
  }
}
