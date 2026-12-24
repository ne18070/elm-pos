import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:elm_boutique/models/opening_hours.dart';
import 'package:elm_boutique/partner/partner_drawer.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_repository.dart';
import 'package:elm_boutique/partner/opening_hours_screen.dart';
import 'package:elm_boutique/partner/partner_signup_screen.dart';
import 'package:elm_boutique/widgets/opening_hours_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Mêmes cas que tests/opening-hours.spec.ts : la règle est partagée
final _hours = OpeningHours.fromJson({
  '1': [
    {'from': '11:00', 'to': '15:00'},
    {'from': '19:00', 'to': '02:00'},
  ],
  '7': [
    {'from': '19:30', 'to': '01:00'},
  ],
})!;

// 2026-12-21 = lundi
DateTime _at(int day, int hour, [int minute = 0]) => DateTime.utc(2026, 12, 20 + day, hour, minute);

class _FakeRepository extends PartnerRepository {
  _FakeRepository()
      : super(SupabaseClient('http://localhost', 'k', authOptions: const AuthClientOptions(autoRefreshToken: false)));

  OpeningHours? saved;

  @override
  Future<void> setOpeningHours(String businessId, OpeningHours? hours) async => saved = hours;
}

void main() {
  group('ouvert ou fermé', () {
    test('deux plages, dont une qui finit le lendemain', () {
      expect(_hours.isOpenAt(_at(1, 11)), isTrue);
      expect(_hours.isOpenAt(_at(1, 15)), isFalse);
      expect(_hours.isOpenAt(_at(2, 1, 59)), isTrue);
      expect(_hours.isOpenAt(_at(2, 2)), isFalse);
    });

    test('dimanche soir déborde sur lundi', () {
      expect(_hours.isOpenAt(_at(1, 0, 30)), isTrue);
      expect(_hours.isOpenAt(_at(1, 1)), isFalse);
      expect(_hours.statusLabel(_at(1, 0, 30)), 'Ouvert · ferme à 1 h');
    });

    test('prochaine ouverture', () {
      expect(_hours.statusLabel(_at(1, 16)), 'Fermé · ouvre à 19 h');
      expect(_hours.statusLabel(_at(6, 3)), 'Fermé · ouvre demain à 19 h 30');
      expect(_hours.statusLabel(_at(2, 3)), 'Fermé · ouvre dimanche à 19 h 30');
    });

    test('24 h/24, et plages qui se suivent', () {
      final always = OpeningHours({for (var d = 1; d <= 7; d++) d: [const OpeningRange(0, 0)]});
      expect(always.statusLabel(_at(3, 12)), 'Ouvert 24 h/24');
      final joined = OpeningHours({
        1: [const OpeningRange(18 * 60, 0)],
        2: [const OpeningRange(0, 3 * 60)],
      });
      expect(joined.statusLabel(_at(1, 20)), 'Ouvert · ferme à 3 h');
    });
  });

  test('illisible ou vide : non indiqués, rien n’est bloqué', () {
    expect(OpeningHours.fromJson(null), isNull);
    expect(OpeningHours.fromJson({}), isNull);
    expect(OpeningHours.fromJson({'1': [{'from': '25:00', 'to': '9'}]}), isNull);
  });

  test('aller-retour JSON et résumé', () {
    expect(OpeningHours.fromJson(_hours.toJson())!.toJson(), _hours.toJson());
    expect(suggestedHours(restaurant: false).summary, 'Lun – Sam : 9 h – 19 h');
    expect(suggestedHours(restaurant: true).summary, 'Tous les jours : 11 h – 23 h');
    expect(_hours.summary, 'Lun : 11 h – 15 h, 19 h – 2 h · Dim : 19 h 30 – 1 h');
  });

  test('coupure et chevauchement', () {
    expect(const OpeningRange(660, 1380).split(), [const OpeningRange(660, 900), const OpeningRange(1140, 1380)]);
    expect(const OpeningRange(540, 1140).split(), [const OpeningRange(540, 780), const OpeningRange(900, 1140)]);
    expect(const OpeningRange(540, 660).split(), isNull);
    expect(_hours.overlapError, isNull);
    expect(
      const OpeningHours({2: [OpeningRange(540, 1140), OpeningRange(1080, 1380)]}).overlapError,
      startsWith('Mardi'),
    );
  });

  test('restaurant fermé : commande refusée ; boutique fermée ou sans horaires : acceptée', () {
    // Ouvert une minute, dans douze heures
    final later = DateTime.now().toUtc().add(const Duration(hours: 12));
    final from = later.hour * 60 + later.minute;
    final closed = {
      'opening_hours': OpeningHours({later.weekday: [OpeningRange(from, (from + 1) % 1440)]}).toJson(),
      'utc_offset_min': 0,
    };
    BoutiqueInfo info(Map<String, dynamic> more) => BoutiqueInfo.fromJson({'id': 'b', 'name': 'B', ...more});
    expect(info({'type': 'restaurant', ...closed}).refusesOrdersNow, isTrue);
    expect(info({'type': 'retail', 'types': ['retail', 'restaurant'], ...closed}).refusesOrdersNow, isTrue);
    expect(info({'type': 'retail', 'types': ['retail'], ...closed}).refusesOrdersNow, isFalse);
    expect(info({'type': 'restaurant'}).refusesOrdersNow, isFalse);
  });

  test('annuaire : filtre Restaurants', () {
    expect(DirectoryKind.restaurant.apiValue, 'restaurant');
    final entry = DirectoryEntry.fromJson(
        {'id': 'b', 'name': 'Chez Fatou', 'has_products': true, 'is_restaurant': true, 'opening_hours': _hours.toJson()});
    expect(entry.isRestaurant, isTrue);
    expect(entry.opening, isNotNull);
    // Serveur sans la migration 264
    expect(DirectoryEntry.fromJson({'id': 'b', 'name': 'B'}).opening, isNull);
  });

  group('espace partenaire', () {
    const resto = PartnerBusiness(id: 'r', name: 'R', role: 'owner', types: {'restaurant'}, features: {'restaurant', 'retail'});
    const shop = PartnerBusiness(id: 's', name: 'S', role: 'owner', types: {'retail'});

    test('étape « horaires » pour un restaurant, sans bloquer la suite', () {
      PartnerSetupStep? step(PartnerBusiness b, ShopProfile p) =>
          partnerSetupSteps(business: b, profile: p, activeProducts: 1, activeServices: null)
              .where((s) => s.id == 'hours')
              .firstOrNull;
      const profile = ShopProfile(name: 'R', directoryListed: true);
      expect(step(resto, profile)!.done, isFalse);
      expect(step(resto, profile)!.essential, isFalse);
      expect(step(resto, profile.copyWith(openingHours: (value: _hours)))!.done, isTrue);
      expect(step(shop, profile), isNull);
      expect(step(resto, const ShopProfile(name: 'R', directoryListed: true, openingHoursSupported: false)), isNull);
    });

    test('modifier le logo garde les horaires', () {
      final p = const ShopProfile(name: 'R', directoryListed: true).copyWith(openingHours: (value: _hours));
      expect(p.copyWith(logoUrl: 'x').openingHours, _hours);
      expect(p.copyWith(openingHours: (value: null)).openingHours, isNull);
    });

    testWidgets('coupure ajoutée, recopiée, puis enregistrée — petit écran, grand texte', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final repository = _FakeRepository();
      await tester.pumpWidget(MaterialApp(home: OpeningHoursScreen(repository: repository, business: resto)));
      await tester.tap(find.text('Ajouter une coupure').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Copier sur les autres jours').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copier sur les autres jours').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enregistrer'));
      await tester.pumpAndSettle();
      expect(repository.saved!.summary, 'Tous les jours : 11 h – 15 h, 19 h – 23 h');
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('choix de l’activité : Restaurant', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    BusinessKind? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BusinessKindPicker(value: BusinessKind.boutique, onChanged: (k) => picked = k)),
    ));
    await tester.tap(find.text('Restaurant'));
    expect(picked, BusinessKind.restaurant);
    expect(BusinessKind.fromSector('restaurant'), BusinessKind.restaurant);
    expect(tester.takeException(), isNull);
  });

  testWidgets('horaires de la semaine au toucher', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: OpeningHoursLine(opening: ShopOpening(_hours)))));
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(find.text('11 h – 15 h, 19 h – 2 h'), findsOneWidget);
    expect(find.text('Fermé'), findsNWidgets(5));
  });
}
