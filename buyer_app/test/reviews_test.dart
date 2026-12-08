import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:elm_boutique/models/review.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('résumé : moyenne, nombre et répartition', () {
    final summary = ReviewSummary.fromJson({
      'count': 4,
      'average': 4.5,
      'distribution': {'1': 0, '2': 0, '3': 0, '4': 2, '5': 2},
    });
    expect(summary.isEmpty, isFalse);
    expect(summary.average, 4.5);
    expect(summary.share(5), 0.5);
    expect(summary.share(1), 0);
    expect(formatRating(summary.average!), '4,5');
  });

  test('résumé sans avis (moyenne null) : vide', () {
    final summary = ReviewSummary.fromJson({'count': 0, 'average': null, 'distribution': {}});
    expect(summary.isEmpty, isTrue);
    expect(summary.share(3), 0);
  });

  test('avis : commentaire vide ignoré, note anonyme reprise', () {
    final review = BusinessReview.fromJson({
      'id': 'r1',
      'rating': 4,
      'comment': '   ',
      'author_name': null,
      'source': 'service_order',
      'created_at': '2026-12-01T10:00:00Z',
    });
    expect(review.comment, isNull);
    expect(review.authorName, isNull);
    expect(review.isService, isTrue);
    expect(review.rating, 4);
  });

  test('commande : avis possible seulement payée, remise et pas encore notée', () {
    BoutiqueOrderDetail order(String status, String delivery, [int? rating]) => BoutiqueOrderDetail.fromJson({
          'id': 'o1',
          'status': status,
          'total': 1000,
          'items': [],
          'delivery_status': delivery,
          'review_rating': rating,
        });
    expect(order('paid', 'delivered').canReview, isTrue);
    expect(order('paid', 'picking').canReview, isFalse);
    expect(order('pending', 'delivered').canReview, isFalse);
    expect(order('paid', 'delivered', 5).canReview, isFalse);
    expect(order('paid', 'delivered', 5).reviewRating, 5);
  });

  test('annuaire : note lue (numeric renvoyé en texte ou en nombre)', () {
    final base = {'id': 'b1', 'name': 'Chez Awa', 'has_products': true, 'has_services': false};
    final asText = DirectoryEntry.fromJson({...base, 'rating_avg': '4.7', 'rating_count': 12});
    expect(asText.ratingAverage, 4.7);
    expect(asText.ratingCount, 12);
    final none = DirectoryEntry.fromJson(base);
    expect(none.ratingAverage, isNull);
    expect(none.ratingCount, 0);
  });

  test('réponse de la boutique : lue, modifiée, retirée', () {
    final review = BusinessReview.fromJson({
      'id': 'r2',
      'rating': 2,
      'comment': 'Livraison en retard',
      'author_name': 'Awa D.',
      'source': 'boutique_order',
      'created_at': '2026-12-01T10:00:00Z',
      'reply': ' Désolés, le livreur était malade. ',
      'replied_at': '2026-12-02T09:00:00Z',
      'hidden_at': null,
    });
    expect(review.reply, 'Désolés, le livreur était malade.');
    expect(review.repliedAt, isNotNull);
    expect(review.hidden, isFalse);
    final edited = review.withReply('Merci, geste commercial offert.');
    expect(edited.reply, 'Merci, geste commercial offert.');
    expect(edited.comment, 'Livraison en retard');
    final removed = review.withReply(null);
    expect(removed.reply, isNull);
    expect(removed.repliedAt, isNull);
  });

  test('signalement : signalable une seule fois, statut selon la décision d’ELM', () {
    Map<String, dynamic> row([Map<String, dynamic> extra = const {}]) => {
          'id': 'r3',
          'rating': 1,
          'source': 'boutique_order',
          'created_at': '2026-12-01T10:00:00Z',
          ...extra,
        };
    final fresh = BusinessReview.fromJson(row());
    expect(fresh.canReport, isTrue);
    expect(fresh.reportPending, isFalse);

    final reported = fresh.withReport(ReviewReportReason.insult);
    expect(reported.canReport, isFalse);
    expect(reported.reportPending, isTrue);
    expect(reported.reportReason, ReviewReportReason.insult);

    final kept = BusinessReview.fromJson(row({
      'reported_at': '2026-12-02T10:00:00Z',
      'report_reason': 'personal_data',
      'report_resolved_at': '2026-12-03T10:00:00Z',
    }));
    expect(kept.reportReason, ReviewReportReason.personalData);
    expect(kept.reportPending, isFalse);
    expect(kept.canReport, isFalse);

    final hidden = BusinessReview.fromJson(row({'hidden_at': '2026-12-03T10:00:00Z', 'hidden_reason': 'Faux avis'}));
    expect(hidden.hidden, isTrue);
    expect(hidden.hiddenReason, 'Faux avis');
    expect(hidden.canReport, isFalse);
  });
}
