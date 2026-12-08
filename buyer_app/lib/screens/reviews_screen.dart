import 'package:flutter/material.dart';

import '../data/boutique_repository.dart';
import '../models/review.dart';
import '../widgets/common.dart';
import '../widgets/review_widgets.dart';

/// Avis vérifiés d'un établissement : moyenne et répartition, puis les derniers avis.
/// Chaque avis vient d'un achat réel (commande reçue ou prestation terminée).
class ReviewsScreen extends StatefulWidget {
  const ReviewsScreen({
    super.key,
    required this.repository,
    required this.businessId,
    required this.businessName,
    this.initialSummary,
  });

  final BoutiqueRepository repository;
  final String businessId;
  final String businessName;
  final ReviewSummary? initialSummary;

  @override
  State<ReviewsScreen> createState() => _ReviewsScreenState();
}

class _ReviewsScreenState extends State<ReviewsScreen> {
  late ReviewSummary? _summary = widget.initialSummary;
  List<BusinessReview> _reviews = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  /// « Avec commentaire » : masque les notes seules
  bool _withComment = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        widget.repository.reviewSummary(widget.businessId),
        widget.repository.reviews(widget.businessId, withComment: _withComment),
      ]);
      if (!mounted) return;
      final page = results[1] as List<BusinessReview>;
      setState(() {
        _summary = results[0] as ReviewSummary;
        _reviews = page;
        _hasMore = page.length == BoutiqueRepository.reviewsPageSize;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossible de charger les avis. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.repository.reviews(
        widget.businessId,
        offset: _reviews.length,
        withComment: _withComment,
      );
      if (!mounted) return;
      setState(() {
        _reviews = [..._reviews, ...page];
        _hasMore = page.length == BoutiqueRepository.reviewsPageSize;
      });
    } catch (_) {
      // Un nouveau défilement relancera le chargement
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _setFilter(bool withComment) {
    if (withComment == _withComment) return;
    setState(() => _withComment = withComment);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Avis · ${widget.businessName}', maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null && _reviews.isEmpty) return ErrorView(message: _error!, onRetry: _load);
    final summary = _summary;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.extentAfter < 400) _loadMore();
        return false;
      },
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            if (summary != null && !summary.isEmpty) _SummaryCard(summary: summary),
            const SizedBox(height: 12),
            const _VerifiedNote(),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(label: const Text('Tous'), selected: !_withComment, onSelected: (_) => _setFilter(false)),
                ChoiceChip(
                  label: const Text('Avec commentaire'),
                  selected: _withComment,
                  onSelected: (_) => _setFilter(true),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_reviews.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Text(
                  _withComment
                      ? 'Aucun avis avec commentaire pour le moment.'
                      : 'Pas encore d’avis. Les clients peuvent en laisser un après avoir reçu leur commande.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              )
            else
              for (final review in _reviews) _ReviewTile(review: review, businessName: widget.businessName),
            if (_loadingMore)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))),
              ),
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.summary});

  final ReviewSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Column(
              children: [
                Text(
                  formatRating(summary.average!),
                  style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800),
                ),
                RatingStars(rating: summary.average!, size: 18),
                const SizedBox(height: 4),
                Text('${summary.count} avis', style: theme.textTheme.bodySmall),
              ],
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                children: [
                  for (var star = 5; star >= 1; star--)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          SizedBox(width: 14, child: Text('$star', style: theme.textTheme.bodySmall)),
                          Icon(Icons.star_rounded, size: 12, color: starColor(context)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: summary.share(star),
                                minHeight: 8,
                                backgroundColor: scheme.surfaceContainerHighest,
                                color: starColor(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 28,
                            child: Text(
                              '${summary.distribution[star] ?? 0}',
                              textAlign: TextAlign.end,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VerifiedNote extends StatelessWidget {
  const _VerifiedNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.verified_outlined, size: 18, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Avis vérifiés : seuls les clients qui ont reçu leur commande ou leur prestation peuvent '
            'noter, une fois par achat.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _ReviewTile extends StatelessWidget {
  const _ReviewTile({required this.review, required this.businessName});

  final BusinessReview review;
  final String businessName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final date = formatReviewDate(review.createdAt);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              RatingStars(rating: review.rating.toDouble(), size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${review.authorName ?? 'Client vérifié'} · $date',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (review.comment != null) ...[
            const SizedBox(height: 6),
            Text(review.comment!, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
          ],
          const SizedBox(height: 4),
          Text(
            review.isService ? 'Après une prestation' : 'Après une commande',
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (review.reply != null) ...[
            const SizedBox(height: 8),
            ReviewReplyBox(businessName: businessName, reply: review.reply!, repliedAt: review.repliedAt),
          ],
        ],
      ),
    );
  }
}
