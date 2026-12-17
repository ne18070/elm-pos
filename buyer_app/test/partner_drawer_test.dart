import 'package:elm_boutique/partner/partner_drawer.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerBusiness shop({String role = 'owner', Set<String> types = const {'retail'}, Set<String> features = const {}}) =>
    PartnerBusiness(id: 'b1', name: 'Chez Awa', role: role, types: types, features: features);

const emptyProfile = ShopProfile(name: 'Chez Awa', directoryListed: true);

void main() {
  group('Mise en route', () {
    test('boutique : coordonnées, logo, produit, annuaire', () {
      final steps = partnerSetupSteps(
        business: shop(),
        profile: emptyProfile,
        activeProducts: 0,
        activeServices: null,
      );
      expect(steps.map((s) => s.id), ['logo', 'phone', 'address', 'product', 'directory']);
      expect(steps.where((s) => s.done).map((s) => s.id), ['directory']);
      expect(steps.firstWhere((s) => s.id == 'product').target, SetupTarget.products);
    });

    test('services seuls : prestation au lieu du produit', () {
      final steps = partnerSetupSteps(
        business: shop(types: {'service'}),
        profile: emptyProfile,
        activeProducts: 0,
        activeServices: 2,
      );
      expect(steps.map((s) => s.id), isNot(contains('product')));
      final service = steps.firstWhere((s) => s.id == 'service');
      expect(service.done, isTrue);
      expect(service.target, SetupTarget.catalog);
    });

    test('profil pas encore lu : aucune fausse étape « à faire »', () {
      final steps = partnerSetupSteps(
        business: shop(),
        profile: null,
        activeProducts: 3,
        activeServices: null,
      );
      expect(steps.map((s) => s.id), ['product']);
      expect(steps.single.done, isTrue);
    });

    test('boutique complète : tout est fait', () {
      final steps = partnerSetupSteps(
        business: shop(),
        profile: const ShopProfile(
          name: 'Chez Awa',
          directoryListed: true,
          phone: '771234567',
          address: 'Dakar',
          logoUrl: 'https://x/logo.png',
        ),
        activeProducts: 1,
        activeServices: null,
      );
      expect(steps.every((s) => s.done), isTrue);
    });
  });

  group('Rôles', () {
    test('abonnement : propriétaire seul ; mise en route : propriétaire et admin', () {
      expect(const PartnerMenuAccess('owner').canManageSubscription, isTrue);
      expect(const PartnerMenuAccess('admin').canManageSubscription, isFalse);
      expect(const PartnerMenuAccess('manager').canManageSubscription, isFalse);
      expect(const PartnerMenuAccess('admin').seesSetupGuide, isTrue);
      expect(const PartnerMenuAccess('manager').seesSetupGuide, isFalse);
      expect(partnerRoleLabel('manager'), 'Gérant');
    });

    test('initiales de l’avatar', () {
      expect(partnerInitials('Awa Diop'), 'AD');
      expect(partnerInitials('moussa'), 'M');
      expect(partnerInitials('jean-paul.sarr'), 'JP');
      expect(partnerInitials('  '), '?');
    });
  });

  Future<void> pumpDrawer(
    WidgetTester tester, {
    required String role,
    List<PartnerSetupStep>? steps,
    VoidCallback? onOpenDeliveries,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final key = GlobalKey<ScaffoldState>();
    final business = shop(role: role);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          key: key,
          drawer: PartnerDrawer(
            user: null,
            business: business,
            businessCount: 2,
            subscription: null,
            setupSteps: steps ??
                partnerSetupSteps(business: business, profile: emptyProfile, activeProducts: 0, activeServices: null),
            unansweredReviews: 3,
            onSwitchBusiness: () {},
            onOpenTarget: (_) {},
            onOpenReviews: () {},
            onNotifications: () {},
            onContact: () {},
            onDeleteAccount: () {},
            onSignOut: () {},
            onOpenDeliveries: onOpenDeliveries,
          ),
          body: const SizedBox.shrink(),
        ),
      ),
    );
    key.currentState!.openDrawer();
    await tester.pumpAndSettle();
  }

  testWidgets('propriétaire : groupes, abonnement, mise en route, déconnexion', (tester) async {
    await pumpDrawer(tester, role: 'owner');
    expect(find.text('Mise en route'), findsOneWidget);
    expect(find.text('1 / 5'), findsOneWidget);
    expect(find.text('Propriétaire'), findsOneWidget);
    expect(find.text('Se déconnecter'), findsOneWidget);
    final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    for (final label in ['COMPTE', 'Abonnement', 'PARAMÈTRES', 'Avis clients', 'AIDE', 'Supprimer mon compte']) {
      await tester.scrollUntilVisible(find.text(label), 120, scrollable: list);
      // ensureVisible saute sans mise en page : sans ce pump, la recherche suivante
      // lit des positions périmées et fait défiler au-delà de l'élément
      await tester.pump();
      expect(find.text(label), findsOneWidget);
    }
    // Pas de doublons : l'en-tête change de boutique, l'onglet « Ma boutique » est en bas
    expect(find.text('Changer de boutique'), findsNothing);
    // La déconnexion reste à l'écran, même en bas de la liste
    expect(find.text('Se déconnecter').hitTestable(), findsOneWidget);
  });

  testWidgets('gérant : ni abonnement ni mise en route', (tester) async {
    await pumpDrawer(tester, role: 'manager');
    expect(find.text('Abonnement'), findsNothing);
    expect(find.text('Mise en route'), findsNothing);
    expect(find.text('Gérant'), findsOneWidget);
    expect(find.text('Se déconnecter'), findsOneWidget);
  });

  testWidgets('« Mes livraisons » : seulement si le compte est aussi livreur', (tester) async {
    await pumpDrawer(tester, role: 'manager');
    expect(find.text('Mes livraisons'), findsNothing);

    var opened = 0;
    await pumpDrawer(tester, role: 'manager', onOpenDeliveries: () => opened++);
    await tester.tap(find.text('Mes livraisons'));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('déconnexion : en bas, hors de la liste qui défile', (tester) async {
    await pumpDrawer(tester, role: 'owner');
    final listBottom = tester.getBottomLeft(find.byType(ListView)).dy;
    final logoutTop = tester.getTopLeft(find.text('Se déconnecter')).dy;
    expect(logoutTop, greaterThanOrEqualTo(listBottom));
  });

  testWidgets('carte de mise en route : transmet l’étape touchée, vide quand tout est fait', (tester) async {
    final steps = partnerSetupSteps(business: shop(), profile: emptyProfile, activeProducts: 0, activeServices: null);
    PartnerSetupStep? opened;
    var showAll = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PartnerSetupCard(steps: steps, onOpen: (s) => opened = s, onShowAllTabs: () => showAll++),
      ),
    ));
    await tester.tap(find.text('Indiquer votre téléphone'));
    expect(opened?.id, 'phone');
    await tester.tap(find.text('Afficher tous les onglets'));
    expect(showAll, 1);

    final allDone = [for (final s in steps) PartnerSetupStep(id: s.id, label: s.label, done: true, target: s.target)];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PartnerSetupCard(steps: allDone, onOpen: (_) {})),
    ));
    expect(find.text('Mise en route'), findsNothing);
  });

  group('Menu commun (boutique, gestion, livreur)', () {
    Future<void> pumpShell(WidgetTester tester, {VoidCallback? onLeave, VoidCallback? onDelete}) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('Mes livraisons')),
            drawer: PartnerDrawerShell(
              header: const PartnerDrawerHeader(name: 'Awa Diop', subtitle: '+221771234567'),
              onLeave: onLeave,
              leaveLabel: 'Retour à Chez Awa',
              onSignOut: () {},
              children: partnerHelpItems(context, onContact: () {}, onDeleteAccount: onDelete),
            ),
          ),
        ),
      ));
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
    }

    testWidgets('en-tête, aide, suppression, retour et déconnexion', (tester) async {
      var left = false;
      await pumpShell(tester, onLeave: () => left = true, onDelete: () {});
      expect(find.text('Awa Diop'), findsOneWidget);
      expect(find.text('AD'), findsOneWidget);
      expect(find.text('Nous contacter'), findsOneWidget);
      expect(find.text('Supprimer mon compte'), findsOneWidget);
      expect(find.text('Se déconnecter'), findsOneWidget);
      await tester.tap(find.text('Retour à Chez Awa'));
      await tester.pumpAndSettle();
      expect(left, isTrue);
      // Le menu s'est fermé avant l'action
      expect(find.text('Se déconnecter'), findsNothing);
    });

    testWidgets('sans écran derrière : pas de retour', (tester) async {
      await pumpShell(tester);
      expect(find.text('Retour à Chez Awa'), findsNothing);
      expect(find.text('Supprimer mon compte'), findsNothing);
    });
  });
}
