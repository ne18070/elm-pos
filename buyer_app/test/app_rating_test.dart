import 'package:elm_boutique/services/app_rating.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime(2026, 12, 16, 12);

  group('AppRating.shouldAsk', () {
    test('pas avant la 2e réussite', () {
      expect(AppRating.shouldAsk(successes: 0, lastAsked: null, now: now), isFalse);
      expect(AppRating.shouldAsk(successes: 1, lastAsked: null, now: now), isFalse);
      expect(AppRating.shouldAsk(successes: 2, lastAsked: null, now: now), isTrue);
    });

    test('une fois tous les 120 jours', () {
      final recent = now.subtract(const Duration(days: 30));
      final old = now.subtract(const Duration(days: 120));
      expect(AppRating.shouldAsk(successes: 5, lastAsked: recent, now: now), isFalse);
      expect(AppRating.shouldAsk(successes: 5, lastAsked: old, now: now), isTrue);
    });
  });

  group('AppRating.recordSuccesses', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('ne compte une réussite qu’une fois', () async {
      expect(await AppRating.recordSuccesses(['order:a', 'order:b']), 2);
      expect(await AppRating.recordSuccesses(['order:a', 'order:b']), 0);
      expect(await AppRating.recordSuccess('order:c'), 1);
      expect(await AppRating.recordSuccesses(['', 'order:c']), 0);
    });

    test('garde les 50 plus récentes', () async {
      await AppRating.recordSuccesses([for (var i = 0; i < 60; i++) 'order:$i']);
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getStringList('app_rating_successes')!;
      expect(kept, hasLength(50));
      expect(kept.last, 'order:59');
    });
  });

  group('AppRating : réussites en attente', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<List<String>> pending() async =>
        (await SharedPreferences.getInstance()).getStringList('app_rating_pending') ?? const [];

    test('premier remplissage = point de départ, rien en attente', () async {
      await AppRating.recordSuccesses(['order:a', 'order:b', 'order:c']);
      expect(await pending(), isEmpty);
      await AppRating.recordSuccess('order:d');
      expect(await pending(), ['order:d']);
    });

    testWidgets('avis à donner : reste en attente ; ensuite une seule chance', (tester) async {
      await tester.runAsync(() async {
        await AppRating.recordSuccess('order:old');
        await tester.pumpWidget(const SizedBox());
        final context = tester.element(find.byType(SizedBox));

        await AppRating.noteSuccess(context, 'order:new', reviewPending: true);
        expect(await pending(), ['order:new']);

        await AppRating.noteSuccess(context, 'order:new', reviewPending: false);
        expect(await pending(), isEmpty);

        // Commande déjà traitée rouverte : jamais remise en attente
        await AppRating.noteSuccess(context, 'order:new', reviewPending: false);
        await AppRating.noteSuccess(context, 'order:old', reviewPending: false);
        expect(await pending(), isEmpty);
      });
    });
  });

  test('les clés ne contiennent jamais le jeton client', () {
    expect(AppRating.orderKey('6f1c…'), 'order:6f1c…');
    expect(AppRating.serviceKey('Atelier Diop', 'Demande n° 42'), 'service:Atelier Diop|Demande n° 42');
  });
}
