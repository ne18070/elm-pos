import 'package:elm_boutique/partner/appointments_tab.dart';
import 'package:elm_boutique/partner/orders_tab.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/service_orders_tab.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Atelier : Travaux ou Rendez-vous', () {
    test('des demandes attendent : « Rendez-vous », comme l’annonce la pastille', () {
      expect(workshopShowsAppointments(current: false, pending: 2, userPicked: false), isTrue);
    });

    test('aucune demande : « Travaux »', () {
      expect(workshopShowsAppointments(current: false, pending: 0, userPicked: false), isFalse);
    });

    test('choix de la personne respecté', () {
      expect(workshopShowsAppointments(current: false, pending: 3, userPicked: true), isFalse);
    });

    test('dernière demande traitée : pas de retour automatique sur « Travaux »', () {
      expect(workshopShowsAppointments(current: true, pending: 0, userPicked: false), isTrue);
    });
  });

  group('Statut des travaux affiché', () {
    test('rien en attente mais des travaux en cours : « En cours »', () {
      expect(workshopStatusFor({'attente': 0, 'en_cours': 3}, null), 'en_cours');
    });

    test('des travaux en attente : « En attente » d’abord', () {
      expect(workshopStatusFor({'attente': 1, 'en_cours': 3}, null), 'attente');
    });

    test('tout est vide : « En attente »', () {
      expect(workshopStatusFor({}, null), 'attente');
    });

    test('statut choisi : gardé, même vide', () {
      expect(workshopStatusFor({'attente': 2}, 'termine'), 'termine');
    });
  });

  group('Recherche dans Commandes', () {
    final order = PartnerOrder.fromJson({
      'id': 'a1b2c3d4-0000-4000-8000-000000000000',
      'customer_name': 'Awa Diop',
      'customer_phone': '+221 77 123 45 67',
      'customer_phone2': '+221 76 999 88 77',
    });

    test('par nom, sans tenir compte des majuscules', () {
      expect(orderMatchesSearch(order, 'awa'), isTrue);
      expect(orderMatchesSearch(order, 'Moussa'), isFalse);
    });

    test('par référence, avec ou sans #', () {
      expect(orderMatchesSearch(order, order.reference), isTrue);
      expect(orderMatchesSearch(order, 'a1b2'), isTrue);
      expect(orderMatchesSearch(order, '#A1B2'), isTrue);
    });

    test('par numéro : seuls les chiffres comptent, second numéro compris', () {
      expect(orderMatchesSearch(order, '77 123'), isTrue);
      expect(orderMatchesSearch(order, '999 88'), isTrue);
      expect(orderMatchesSearch(order, '12'), isFalse);
      expect(orderMatchesSearch(order, '70 000'), isFalse);
    });

    test('recherche vide : tout', () {
      expect(orderMatchesSearch(order, '  '), isTrue);
    });
  });
}
