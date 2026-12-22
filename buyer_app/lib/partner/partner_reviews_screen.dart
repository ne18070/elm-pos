import 'package:flutter/material.dart';

import '../models/review.dart';
import '../services/analytics.dart';
import '../widgets/common.dart';
import '../widgets/review_widgets.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// « Avis clients » de l'espace partenaire (Ma boutique) : la note, les avis, et une
/// réponse publique à chacun (migration 193). L'avis lui-même ne se modifie pas.
class PartnerReviewsScreen extends StatefulWidget {
  const PartnerReviewsScreen({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<PartnerReviewsScreen> createState() => _PartnerReviewsScreenState();
}

class _PartnerReviewsScreenState extends State<PartnerReviewsScreen> {
  ReviewSummary? _summary;
  List<BusinessReview> _reviews = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  /// « Sans réponse » : ce qui reste à traiter
  bool _unansweredOnly = false;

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
        widget.repository.reviewSummary(widget.business.id),
        widget.repository.reviews(widget.business.id, unansweredOnly: _unansweredOnly),
      ]);
      if (!mounted) return;
      final page = results[1] as List<BusinessReview>;
      setState(() {
        _summary = results[0] as ReviewSummary;
        _reviews = page;
        _hasMore = page.length == PartnerRepository.reviewsPageSize;
      });
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _loading) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.repository.reviews(
        widget.business.id,
        offset: _reviews.length,
        unansweredOnly: _unansweredOnly,
      );
      if (!mounted) return;
      setState(() {
        _reviews = [..._reviews, ...page];
        _hasMore = page.length == PartnerRepository.reviewsPageSize;
      });
    } catch (_) {
      // Un nouveau défilement relancera le chargement
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _setFilter(bool unansweredOnly) {
    if (unansweredOnly == _unansweredOnly) return;
    setState(() => _unansweredOnly = unansweredOnly);
    _load();
  }

  Future<void> _reply(BusinessReview review) async {
    final saved = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ReplySheet(review: review, businessName: widget.business.name, repository: widget.repository),
    );
    if (saved == null || !mounted) return;
    final reply = saved.trim().isEmpty ? null : saved.trim();
    setState(() {
      _reviews = [
        for (final r in _reviews)
          if (r.id == review.id) r.withReply(reply) else r,
      ];
      // Filtre « Sans réponse » : l'avis traité quitte la liste
      if (_unansweredOnly && reply != null) _reviews.removeWhere((r) => r.id == review.id);
    });
    showPartnerToast(context, reply == null ? 'Réponse retirée.' : 'Réponse publiée.');
  }

  Future<void> _report(BusinessReview review) async {
    final reason = await showModalBottomSheet<ReviewReportReason>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ReportSheet(review: review, repository: widget.repository),
    );
    if (reason == null || !mounted) return;
    setState(() {
      _reviews = [
        for (final r in _reviews)
          if (r.id == review.id) r.withReport(reason) else r,
      ];
    });
    showPartnerToast(context, 'Avis signalé à ELM. Nous l’examinons sous 24 h.');
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.partnerReviews);
    return Scaffold(
      appBar: AppBar(title: const Text('Avis clients')),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null && _reviews.isEmpty) return ErrorView(message: _error!, onRetry: _load);
    final theme = Theme.of(context);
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
            if (summary != null && !summary.isEmpty)
              Row(
                children: [
                  Text(
                    formatRating(summary.average!),
                    style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RatingStars(rating: summary.average!, size: 20),
                      Text('${summary.count} avis vérifiés', style: theme.textTheme.bodySmall),
                    ],
                  ),
                ],
              ),
            const SizedBox(height: 8),
            Text(
              'Votre réponse est publique : elle s’affiche sous l’avis, pour tous les clients. '
              'Remerciez, expliquez, proposez une solution — restez courtois.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(label: const Text('Tous'), selected: !_unansweredOnly, onSelected: (_) => _setFilter(false)),
                ChoiceChip(
                  label: const Text('Sans réponse'),
                  selected: _unansweredOnly,
                  onSelected: (_) => _setFilter(true),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const ListSkeleton(count: 3, inline: true, padding: EdgeInsets.only(top: 8))
            else if (_reviews.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Text(
                  _unansweredOnly
                      ? 'Vous avez répondu à tous les avis.'
                      : 'Pas encore d’avis. Vos clients peuvent noter après avoir reçu leur commande '
                          'ou leur prestation.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else
              for (final review in _reviews)
                _PartnerReviewTile(
                  review: review,
                  businessName: widget.business.name,
                  onReply: () => _reply(review),
                  onReport: () => _report(review),
                ),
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

class _PartnerReviewTile extends StatelessWidget {
  const _PartnerReviewTile({
    required this.review,
    required this.businessName,
    required this.onReply,
    required this.onReport,
  });

  final BusinessReview review;
  final String businessName;
  final VoidCallback onReply;
  final VoidCallback onReport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              RatingStars(rating: review.rating.toDouble()),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${review.authorName ?? 'Client vérifié'} · ${formatReviewDate(review.createdAt)}',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (review.hidden)
                const StatusChip(label: 'Masqué par ELM')
              else if (review.held)
                const StatusChip(label: 'En vérification', tone: StatusTone.info)
              else if (review.reportPending)
                const StatusChip(label: 'Signalé', tone: StatusTone.info)
              else if (review.reportResolvedAt != null)
                const StatusChip(label: 'Maintenu par ELM'),
            ],
          ),
          if (review.hidden && (review.hiddenReason ?? '').isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Motif : ${review.hiddenReason}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (review.held && !review.hidden) ...[
            const SizedBox(height: 4),
            Text(
              'ELM vérifie cet avis avant de le publier : il n’est pas encore visible ni compté dans votre note.',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (review.reportPending) ...[
            const SizedBox(height: 4),
            Text(
              'En cours d’examen par ELM${review.reportReason == null ? '' : ' · ${review.reportReason!.label}'}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (review.comment != null) ...[
            const SizedBox(height: 6),
            Text(review.comment!, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
          ],
          const SizedBox(height: 2),
          Text(
            review.isService ? 'Après une prestation' : 'Après une commande',
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (review.reply != null) ...[
            const SizedBox(height: 8),
            ReviewReplyBox(businessName: businessName, reply: review.reply!, repliedAt: review.repliedAt),
          ],
          if (!review.hidden)
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: onReply,
                  icon: Icon(review.reply == null ? Icons.reply_rounded : Icons.edit_outlined, size: 18),
                  label: Text(review.reply == null ? 'Répondre' : 'Modifier la réponse'),
                ),
                if (review.canReport)
                  TextButton.icon(
                    onPressed: onReport,
                    icon: const Icon(Icons.flag_outlined, size: 18),
                    label: const Text('Signaler à ELM'),
                    style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Saisie de la réponse. Renvoie le texte enregistré (vide = retirée), null si annulé.
class _ReplySheet extends StatefulWidget {
  const _ReplySheet({required this.review, required this.businessName, required this.repository});

  final BusinessReview review;
  final String businessName;
  final PartnerRepository repository;

  @override
  State<_ReplySheet> createState() => _ReplySheetState();
}

class _ReplySheetState extends State<_ReplySheet> {
  late final _text = TextEditingController(text: widget.review.reply ?? '');
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save(String value) async {
    setState(() => _saving = true);
    try {
      await widget.repository.replyToReview(widget.review.id, value);
      if (mounted) Navigator.of(context).pop(value);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showPartnerToast(context, partnerErrorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final review = widget.review;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Répondre à ${review.authorName ?? 'ce client'}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Row(children: [RatingStars(rating: review.rating.toDouble())]),
            if (review.comment != null) ...[
              const SizedBox(height: 4),
              Text(
                '« ${review.comment!} »',
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              autofocus: true,
              enabled: !_saving,
              maxLines: 5,
              minLines: 3,
              maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Réponse publique de ${widget.businessName}',
                hintText: 'Merci pour votre retour…',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _saving || _text.text.trim().isEmpty ? null : () => _save(_text.text),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: _saving
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Publier la réponse'),
            ),
            if (review.reply != null)
              TextButton(
                onPressed: _saving ? null : () => _save(''),
                style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                child: const Text('Retirer la réponse'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Signalement d'un avis à ELM. Renvoie le motif envoyé, null si annulé.
class _ReportSheet extends StatefulWidget {
  const _ReportSheet({required this.review, required this.repository});

  final BusinessReview review;
  final PartnerRepository repository;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  final _details = TextEditingController();
  ReviewReportReason? _reason;
  bool _sending = false;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() => _sending = true);
    try {
      await widget.repository.reportReview(widget.review.id, reason, details: _details.text);
      if (mounted) Navigator.of(context).pop(reason);
    } catch (e) {
      if (mounted) {
        setState(() => _sending = false);
        showPartnerToast(context, partnerErrorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Signaler cet avis à ELM', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'ELM l’examine sous 24 h et le masque s’il enfreint les règles. Un avis simplement '
                'négatif reste visible : répondez-y plutôt.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              RadioGroup<ReviewReportReason>(
                groupValue: _reason,
                onChanged: (value) {
                  if (!_sending) setState(() => _reason = value);
                },
                child: Column(
                  children: [
                    for (final reason in ReviewReportReason.values)
                      RadioListTile<ReviewReportReason>(
                        contentPadding: EdgeInsets.zero,
                        value: reason,
                        title: Text(reason.label),
                        subtitle: Text(reason.hint),
                      ),
                  ],
                ),
              ),
              TextField(
                controller: _details,
                enabled: !_sending,
                maxLines: 3,
                minLines: 2,
                maxLength: 1000,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Détail (facultatif)'),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: _reason == null || _sending ? null : _send,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                child: _sending
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Text('Signaler à ELM'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
