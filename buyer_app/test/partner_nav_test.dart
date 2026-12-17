import 'package:elm_boutique/partner/partner_drawer.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<PartnerTab> tabs({
  bool products = true,
  bool services = true,
  bool serviceFirst = false,
  bool onboarding = false,
  Set<PartnerTab> pending = const {},
}) =>
    partnerTabs(
      sellsProducts: products,
      hasServices: services,
      serviceFirst: serviceFirst,
      onboarding: onboarding,
      pendingWork: pending,
    );

/// [sub] apparaît dans [full] dans le même ordre (onglets seulement insérés)
bool isSubsequence(List<PartnerTab> sub, List<PartnerTab> full) {
  var i = 0;
  for (final t in full) {
    if (i < sub.length && sub[i] == t) i++;
  }
  return i == sub.length;
}

void main() {
  group('Onglets', () {
    test('produits ET prestations : un seul onglet Catalogue, 4 onglets au plus', () {
      expect(tabs(onboarding: true), [PartnerTab.shop, PartnerTab.offers]);
      expect(tabs(), [PartnerTab.shop, PartnerTab.offers, PartnerTab.orders, PartnerTab.workshop]);
      expect(tabs(serviceFirst: true),
          [PartnerTab.shop, PartnerTab.offers, PartnerTab.workshop, PartnerTab.orders]);
    });

    test('une seule activité : ses deux onglets, sans Catalogue', () {
      expect(tabs(services: false), [PartnerTab.shop, PartnerTab.products, PartnerTab.orders]);
      expect(tabs(products: false), [PartnerTab.shop, PartnerTab.workshop, PartnerTab.catalog]);
    });

    test('jamais plus de 4 onglets', () {
      for (final products in [false, true]) {
        for (final services in [false, true]) {
          for (final serviceFirst in [false, true]) {
            expect(tabs(products: products, services: services, serviceFirst: serviceFirst).length,
                lessThanOrEqualTo(4));
          }
        }
      }
    });

    test('Ma boutique reste en premier et l’ordre ne change jamais', () {
      for (final serviceFirst in [false, true]) {
        for (final products in [false, true]) {
          final reduced = tabs(onboarding: true, products: products, serviceFirst: serviceFirst);
          final full = tabs(products: products, serviceFirst: serviceFirst);
          expect(reduced.first, PartnerTab.shop);
          expect(full.first, PartnerTab.shop);
          expect(isSubsequence(reduced, full), isTrue, reason: '$reduced ⊄ $full');
        }
      }
    });

    test('du travail en attente reste visible pendant la mise en route', () {
      final withOrder = tabs(onboarding: true, pending: {PartnerTab.orders});
      expect(withOrder, contains(PartnerTab.orders));
      expect(withOrder, isNot(contains(PartnerTab.workshop)));
      expect(isSubsequence(withOrder, tabs()), isTrue);
    });
  });

  group('Onglet d\'arrivée', () {
    test('boutique en activité : Commandes, pas Ma boutique', () {
      final tabs = partnerTabs(sellsProducts: true, hasServices: true, serviceFirst: false, onboarding: false);
      expect(partnerHomeTab(tabs), PartnerTab.orders);
    });

    test('services d\'abord : Atelier', () {
      final tabs = partnerTabs(sellsProducts: true, hasServices: true, serviceFirst: true, onboarding: false);
      expect(partnerHomeTab(tabs), PartnerTab.workshop);
    });

    test('mise en route : Ma boutique', () {
      final tabs = partnerTabs(sellsProducts: true, hasServices: false, serviceFirst: false, onboarding: true);
      expect(partnerHomeTab(tabs), PartnerTab.shop);
    });
  });

  group('Étape de départ', () {
    test('boutique neuve d’un responsable : mise en route', () {
      expect(initialNavPhase(role: 'owner', productCount: 0, serviceCount: 0), PartnerNavPhase.onboarding);
      expect(initialNavPhase(role: 'admin', productCount: 0, serviceCount: null), PartnerNavPhase.onboarding);
    });

    test('boutique déjà en activité ou gérant : navigation complète', () {
      expect(initialNavPhase(role: 'owner', productCount: 4, serviceCount: 0), PartnerNavPhase.full);
      expect(initialNavPhase(role: 'owner', productCount: 0, serviceCount: 2), PartnerNavPhase.full);
      expect(initialNavPhase(role: 'manager', productCount: 0, serviceCount: 0), PartnerNavPhase.full);
    });

    test('mémorisée par boutique, onglets nouveaux compris', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PartnerNavStore(await SharedPreferences.getInstance());
      expect(store.phase('b1'), isNull);
      await store.setPhase('b1', PartnerNavPhase.full);
      await store.setNewTabs('b1', {PartnerTab.orders, PartnerTab.workshop});
      expect(store.phase('b1'), PartnerNavPhase.full);
      expect(store.phase('b2'), isNull);
      expect(store.newTabs('b1'), {PartnerTab.orders, PartnerTab.workshop});
      await store.setNewTabs('b1', {});
      expect(store.newTabs('b1'), isEmpty);
    });
  });

  group('Fin de la mise en route', () {
    const business = PartnerBusiness(id: 'b1', name: 'Chez Awa', role: 'owner', types: {'retail'});

    List<PartnerSetupStep> steps({String? phone, int products = 0, ShopProfile? profile}) => partnerSetupSteps(
          business: business,
          profile: profile ?? ShopProfile(name: 'Chez Awa', directoryListed: false, phone: phone),
          activeProducts: products,
          activeServices: null,
        );

    test('téléphone + première offre suffisent (logo et adresse facultatifs)', () {
      expect(partnerSetupEssentialsDone(steps(phone: '771234567', products: 1)), isTrue);
    });

    test('il manque le téléphone ou l’offre', () {
      expect(partnerSetupEssentialsDone(steps(products: 1)), isFalse);
      expect(partnerSetupEssentialsDone(steps(phone: '771234567')), isFalse);
    });

    test('profil pas encore lu : jamais « terminé » par défaut', () {
      final unknown = partnerSetupSteps(business: business, profile: null, activeProducts: 3, activeServices: null);
      expect(partnerSetupEssentialsDone(unknown), isFalse);
    });
  });

  group('Halo des nouveaux onglets', () {
    Future<void> pump(WidgetTester tester, {required bool active, bool disableAnimations = false}) =>
        tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: MaterialApp(
              home: Scaffold(
                body: Center(child: PulseHighlight(active: active, child: const Icon(Icons.receipt_long_outlined))),
              ),
            ),
          ),
        );

    testWidgets('actif : anime un halo et marque « nouveau »', (tester) async {
      await pump(tester, active: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AnimatedBuilder), findsWidgets);
      expect(find.bySemanticsLabel('nouveau'), findsOneWidget);
    });

    testWidgets('inactif : l’icône seule', (tester) async {
      await pump(tester, active: false);
      expect(find.bySemanticsLabel('nouveau'), findsNothing);
    });

    testWidgets('animations coupées sur le téléphone : point fixe, pas d’animation en boucle', (tester) async {
      await pump(tester, active: true, disableAnimations: true);
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.bySemanticsLabel('nouveau'), findsOneWidget);
    });
  });

  test('Catalogue : la partie choisie est gardée par boutique', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PartnerNavStore(await SharedPreferences.getInstance());
    expect(store.offersSection('b1'), isNull);
    await store.setOffersSection('b1', OffersSection.services);
    expect(store.offersSection('b1'), OffersSection.services);
    expect(store.offersSection('b2'), isNull);
  });
}
