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

    /// Clés en attente, sans leur date
    Future<List<String>> pending() async => [
          for (final e in (await SharedPreferences.getInstance()).getStringList('app_rating_pending') ?? const <String>[])
            e.substring(0, e.lastIndexOf('@')),
        ];

    test('seule une réussite vue en cours ici est en attente', () async {
      // Historique restauré / achats des boutiques liées : jamais vus en cours ici
      await AppRating.recordSuccesses(['order:a', 'order:b', 'order:c']);
      expect(await pending(), isEmpty);
      // Commande passée sur ce téléphone, puis livrée
      await AppRating.noteOpen(['order:d', null]);
      await AppRating.recordSuccess('order:d');
      expect(await pending(), ['order:d']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('app_rating_open'), isEmpty);
    });

    test('enregistrements simultanés : aucun ajout perdu', () async {
      await AppRating.recordSuccess('order:old');
      await AppRating.noteOpen(['order:a', 'order:b', 'order:c']);
      await Future.wait([
        AppRating.recordSuccesses(['order:a', 'order:b']),
        AppRating.recordSuccess('order:c'),
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('app_rating_successes'), containsAll(['order:old', 'order:a', 'order:b', 'order:c']));
      expect(await pending(), containsAll(['order:a', 'order:b', 'order:c']));
    });

    testWidgets('au-delà de 30 jours, une réussite ne demande plus rien', (tester) async {
      await tester.runAsync(() async {
        final old = DateTime.now().subtract(const Duration(days: 31)).millisecondsSinceEpoch;
        final recent = DateTime.now().subtract(const Duration(days: 2)).millisecondsSinceEpoch;
        SharedPreferences.setMockInitialValues({
          'app_rating_successes': ['order:old', 'order:other', 'order:recent'],
          'app_rating_pending': ['order:old@$old', 'order:other@$old', 'order:recent@$recent'],
        });
        await tester.pumpWidget(const SizedBox());
        final context = tester.element(find.byType(SizedBox));

        await AppRating.noteSuccess(context, 'order:old', reviewPending: false);
        // Expirées retirées (y compris d'autres commandes), la récente reste
        expect(await pending(), ['order:recent']);
      });
    });

    testWidgets('avis à donner : reste en attente ; ensuite une seule chance', (tester) async {
      await tester.runAsync(() async {
        await AppRating.recordSuccess('order:old');
        await AppRating.noteOpen(['order:new']);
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

  test('les clés ne contiennent jamais le jeton', () {
    const token = 'b3f1c0de-secret-token';
    final order = AppRating.orderKey(token: token, id: 'order-id')!;
    final service = AppRating.serviceKey(token);
    expect(order, isNot(contains(token)));
    expect(service, isNot(contains(token)));
    // Même clé quel que soit l'écran (le jeton prime sur l'id)
    expect(AppRating.orderKey(token: token), order);
    expect(AppRating.serviceKey(token), service);
    expect(order, startsWith('order:'));
    expect(service, startsWith('service:'));
    // Sans jeton (achat d'une boutique liée) : l'id ; sans rien : pas de clé
    expect(AppRating.orderKey(id: 'order-id'), 'order:id:order-id');
    expect(AppRating.orderKey(), isNull);
  });
}
