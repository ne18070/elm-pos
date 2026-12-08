// Avis clients publics (migration 192) : uniquement après un achat réel, un par achat.

double? _toDoubleOrNull(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

int _toInt(Object? value) => value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;

/// Moyenne et répartition des notes d'un établissement (business_review_summary).
class ReviewSummary {
  const ReviewSummary({required this.count, this.average, this.distribution = const {}});

  factory ReviewSummary.fromJson(Map<String, dynamic> json) {
    final raw = json['distribution'];
    return ReviewSummary(
      count: _toInt(json['count']),
      average: _toDoubleOrNull(json['average']),
      distribution: {
        for (var star = 1; star <= 5; star++)
          star: raw is Map ? _toInt(raw['$star']) : 0,
      },
    );
  }

  static const empty = ReviewSummary(count: 0);

  final int count;
  final double? average;

  /// Nombre d'avis par note (1 à 5)
  final Map<int, int> distribution;

  bool get isEmpty => count == 0 || average == null;

  /// Part des avis à [star] étoiles (0 à 1), pour les barres de répartition
  double share(int star) => count == 0 ? 0 : (distribution[star] ?? 0) / count;
}

/// Un avis affiché (list_business_reviews).
class BusinessReview {
  const BusinessReview({
    required this.id,
    required this.rating,
    required this.createdAt,
    this.comment,
    this.authorName,
    this.isService = false,
    this.reply,
    this.repliedAt,
    this.hidden = false,
    this.hiddenReason,
    this.reportedAt,
    this.reportReason,
    this.reportResolvedAt,
    this.held = false,
  });

  factory BusinessReview.fromJson(Map<String, dynamic> json) => BusinessReview(
        id: '${json['id']}',
        rating: _toInt(json['rating']).clamp(1, 5),
        comment: (json['comment'] as String?)?.trim().isEmpty ?? true ? null : (json['comment'] as String).trim(),
        authorName: (json['author_name'] as String?)?.trim().isEmpty ?? true ? null : json['author_name'] as String,
        isService: json['source'] == 'service_order',
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        reply: (json['reply'] as String?)?.trim().isEmpty ?? true ? null : (json['reply'] as String).trim(),
        repliedAt: DateTime.tryParse('${json['replied_at'] ?? ''}')?.toLocal(),
        // Lu par l'établissement seulement (table, migration 192) : masqué par ELM
        hidden: json['hidden_at'] != null,
        hiddenReason: json['hidden_reason'] as String?,
        reportedAt: DateTime.tryParse('${json['reported_at'] ?? ''}')?.toLocal(),
        reportReason: ReviewReportReason.fromApi(json['report_reason'] as String?),
        reportResolvedAt: DateTime.tryParse('${json['report_resolved_at'] ?? ''}')?.toLocal(),
        // Retenu avant publication (migration 195) : lu par l'établissement seulement
        held: json['held_at'] != null,
      );

  final String id;
  final int rating;
  final String? comment;

  /// « Awa D. » — null pour les notes reprises d'avant les avis publics
  final String? authorName;

  /// Avis laissé après une prestation (sinon après une commande)
  final bool isService;
  final DateTime createdAt;

  /// Réponse publique de l'établissement (migration 193)
  final String? reply;
  final DateTime? repliedAt;

  /// Masqué par la modération ELM (visible seulement de l'établissement)
  final bool hidden;
  final String? hiddenReason;

  /// Signalé à ELM par l'établissement (migration 194) ; tranché quand resolved
  final DateTime? reportedAt;
  final ReviewReportReason? reportReason;
  final DateTime? reportResolvedAt;

  /// Retenu par ELM avant publication (signal d'auto-évaluation) : pas encore public
  final bool held;

  bool get reportPending => reportedAt != null && reportResolvedAt == null && !hidden;

  /// Encore signalable : ni masqué, ni déjà signalé ou tranché
  bool get canReport => !hidden && reportedAt == null && reportResolvedAt == null;

  BusinessReview withReply(String? reply) => BusinessReview(
        id: id,
        rating: rating,
        comment: comment,
        authorName: authorName,
        isService: isService,
        createdAt: createdAt,
        reply: reply,
        repliedAt: reply == null ? null : DateTime.now(),
        hidden: hidden,
        hiddenReason: hiddenReason,
        reportedAt: reportedAt,
        reportReason: reportReason,
        reportResolvedAt: reportResolvedAt,
        held: held,
      );

  BusinessReview withReport(ReviewReportReason reason) => BusinessReview(
        id: id,
        rating: rating,
        comment: comment,
        authorName: authorName,
        isService: isService,
        createdAt: createdAt,
        reply: reply,
        repliedAt: repliedAt,
        hidden: hidden,
        hiddenReason: hiddenReason,
        reportedAt: reportedAt ?? DateTime.now(),
        reportReason: reason,
        reportResolvedAt: reportResolvedAt,
        held: held,
      );
}

/// Motif d'un signalement d'avis à ELM (valeur API = name, sauf personalData / offTopic)
enum ReviewReportReason {
  insult('insult', 'Propos injurieux', 'Insultes, menaces, propos haineux'),
  personalData('personal_data', 'Données personnelles', 'Nom complet, numéro, adresse d’un employé…'),
  fake('fake', 'Faux avis', 'Pas un vrai client, concurrent, erreur de boutique'),
  offTopic('off_topic', 'Hors sujet / publicité', 'Sans rapport avec l’achat'),
  other('other', 'Autre', 'Précisez dans le détail');

  const ReviewReportReason(this.apiValue, this.label, this.hint);
  final String apiValue;
  final String label;
  final String hint;

  static ReviewReportReason? fromApi(String? value) {
    for (final r in values) {
      if (r.apiValue == value) return r;
    }
    return null;
  }
}

/// « 08/12/2026 »
String formatReviewDate(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}

/// Refus lisible du serveur (commande pas encore reçue, avis déjà donné…).
class ReviewException implements Exception {
  const ReviewException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

/// « 4,6 » (virgule française)
String formatRating(double value) => value.toStringAsFixed(1).replaceAll('.', ',');
