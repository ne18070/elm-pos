import 'package:elm_boutique/partner/partner_nav.dart';
import 'package:elm_boutique/services/analytics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<(String, Map<String, Object>)> events;

  setUp(() {
    events = [];
    Analytics.resetForTest();
    Analytics.debugSink = (name, parameters) => events.add((name, parameters));
  });

  tearDown(Analytics.resetForTest);

  group('pushCategory', () {
    Uri link(String path) => Uri.parse('https://www.elm-app.click$path');

    test('le type envoyé par le serveur prime sur le lien', () {
      // Le résumé du matin mène à Commandes, Atelier ou « À la une » selon le jour
      expect(
        Analytics.pushCategory(link('/partenaire/commandes?business=b1'), kind: 'morning_summary'),
        'morning_summary',
      );
      expect(Analytics.pushCategory(link('/mon-compte'), kind: 'signed_out'), 'signed_out');
    });

    test('un type inconnu retombe sur le lien', () {
      expect(Analytics.pushCategory(link('/partenaire/commandes'), kind: 'nouveau_type'), 'shop_order');
    });

    test('alertes de l’espace partenaire', () {
      expect(Analytics.pushCategory(link('/partenaire/commandes?business=b1&commande=o1')), 'shop_order');
      expect(Analytics.pushCategory(link('/partenaire/rendez-vous?business=b1')), 'shop_appointment');
      expect(Analytics.pushCategory(link('/partenaire/atelier?business=b1')), 'shop_workshop');
      expect(Analytics.pushCategory(link('/partenaire/livraisons')), 'livreur');
      expect(Analytics.pushCategory(link('/partenaire/autre')), 'partner');
    });

    test('« À la une » ouvert depuis un lien de boutique', () {
      expect(
        Analytics.pushCategory(link('/boutique/b1?produit=p1&a_la_une=1')),
        'a_la_une',
      );
      expect(Analytics.pushCategory(link('/services/b1?prestation=s1&a_la_une=1')), 'a_la_une');
    });

    test('notifications des clients', () {
      expect(Analytics.pushCategory(link('/mon-espace/commandes?commande=ABC')), 'client_order');
      expect(Analytics.pushCategory(link('/mon-espace/services?rdv=tok')), 'client_service');
      expect(Analytics.pushCategory(link('/track/secret-token')), 'client_tracking');
      expect(Analytics.pushCategory(link('/mon-compte')), 'client_account');
      expect(Analytics.pushCategory(link('/boutique/b1')), 'shop_link');
      expect(Analytics.pushCategory(link('/')), 'other');
    });

    test('jamais le lien lui-même (jetons, identifiants)', () {
      Analytics.pushOpened(link('/track/jeton-secret-123'));
      expect(events.single.$1, 'push_open');
      expect(events.single.$2, {'category': 'client_tracking'});
    });
  });

  group('événements', () {
    test('noms et paramètres acceptés par Google Analytics, valeurs fermées', () {
      Analytics.shopOpened(services: false);
      Analytics.shopOpened(services: true);
      Analytics.addToCart();
      Analytics.beginCheckout();
      Analytics.orderSent(delivery: true, ownLivreur: false);
      Analytics.orderSent(delivery: true, ownLivreur: true);
      Analytics.orderSent(delivery: false, ownLivreur: false);
      Analytics.serviceRequestSent();
      Analytics.appointmentRequested();
      Analytics.reviewSent(service: true);
      for (final source in ShareSource.values) {
        Analytics.offerShared(service: false, source: source);
      }
      Analytics.dailyPickSkipped();
      for (final action in PartnerAction.values) {
        Analytics.partnerAction(action);
      }
      Analytics.clientsInvited(several: true);
      Analytics.businessCreated(services: true);
      Analytics.morningSummaryToggled(false);
      Analytics.pushOpened(Uri.parse('https://www.elm-app.click/partenaire/commandes'));

      expect(events, isNotEmpty);
      for (final (name, parameters) in events) {
        expect(Analytics.isValidName(name), isTrue, reason: name);
        expect(parameters.length, lessThanOrEqualTo(25));
        parameters.forEach((key, value) {
          expect(Analytics.isValidName(key), isTrue, reason: '$name.$key');
          // Rien de saisi ni de lu du serveur : des mots-clés seulement
          expect(value, isA<String>());
          expect(value as String, matches(RegExp(r'^[a-z_]{1,40}$')), reason: '$name.$key');
        });
      }
    });

    test('« notification_open » est réservé par Firebase : jamais utilisé', () {
      Analytics.pushOpened(Uri.parse('https://www.elm-app.click/'));
      expect(events.map((e) => e.$1), isNot(contains('notification_open')));
    });

    test('commande : livraison, retrait ou son propre livreur', () {
      Analytics.orderSent(delivery: true, ownLivreur: true);
      Analytics.orderSent(delivery: false, ownLivreur: false);
      expect(events.map((e) => e.$2['delivery']), ['own_livreur', 'pickup']);
    });

    test('noms des rapports : valides et uniques', () {
      for (final values in [
        AnalyticsScreen.values.map((s) => s.report),
        ShareSource.values.map((s) => s.report),
        PartnerAction.values.map((a) => a.report),
      ]) {
        final list = values.toList();
        expect(list.toSet().length, list.length);
        for (final name in list) {
          expect(Analytics.isValidName(name), isTrue, reason: name);
        }
      }
    });

    test('noms réservés refusés', () {
      expect(Analytics.isValidName('firebase_test'), isFalse);
      expect(Analytics.isValidName('google_x'), isFalse);
      expect(Analytics.isValidName('ga_x'), isFalse);
      expect(Analytics.isValidName('1abc'), isFalse);
      expect(Analytics.isValidName('a' * 41), isFalse);
      expect(Analytics.isValidName('order_sent'), isTrue);
    });
  });

  group('écrans', () {
    test('le même écran deux fois de suite ne compte qu’une fois', () {
      Analytics.screen(AnalyticsScreen.partnerOrders);
      Analytics.screen(AnalyticsScreen.partnerOrders);
      Analytics.screen(AnalyticsScreen.partnerShop);
      Analytics.screen(AnalyticsScreen.partnerOrders);
      expect(events.map((e) => e.$2['screen_name']), [
        'partenaire_commandes',
        'partenaire_ma_boutique',
        'partenaire_commandes',
      ]);
    });

    test('onglets de l’espace partenaire', () {
      expect(partnerTabScreen(PartnerTab.orders, OffersSection.products), AnalyticsScreen.partnerOrders);
      expect(partnerTabScreen(PartnerTab.workshop, OffersSection.products), AnalyticsScreen.partnerWorkshop);
      expect(partnerTabScreen(PartnerTab.shop, OffersSection.products), AnalyticsScreen.partnerShop);
      expect(partnerTabScreen(PartnerTab.catalog, OffersSection.products), AnalyticsScreen.partnerServices);
      // Catalogue : la partie affichée
      expect(partnerTabScreen(PartnerTab.offers, OffersSection.products), AnalyticsScreen.partnerProducts);
      expect(partnerTabScreen(PartnerTab.offers, OffersSection.services), AnalyticsScreen.partnerServices);
    });
  });

  group('propriétés', () {
    test('espace et activité', () {
      Analytics.setSpace(AnalyticsSpace.livreur);
      Analytics.setActivity(products: true, services: true);
      Analytics.setActivity(products: false, services: true);
      expect(events.map((e) => e.$2), [
        {'espace': 'livreur'},
        {'activite': 'mixte'},
        {'activite': 'services'},
      ]);
    });
  });

  test('sans Firebase ni test : aucun envoi, aucune erreur', () {
    Analytics.resetForTest();
    Analytics.orderSent(delivery: true, ownLivreur: false);
    Analytics.screen(AnalyticsScreen.directory);
    Analytics.setSpace(AnalyticsSpace.client);
    expect(events, isEmpty);
  });
}
