import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/appointment.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/models/my_space_summary.dart';
import 'package:elm_boutique/models/tracking.dart';
import 'package:flutter_test/flutter_test.dart';

MyOrder order(String id, {String status = 'pending', String? delivery}) => MyOrder(
      id: id,
      businessName: 'Boutique',
      createdAt: DateTime(2026, 12, 1),
      status: status,
      source: 'boutique',
      deliveryStatus: delivery,
      deliveryType: 'pickup',
      placedInApp: true,
    );

TrackedRequest request(String token) =>
    TrackedRequest(token: token, businessName: 'Garage', label: 'Réparation', createdAt: DateTime(2026, 12, 1));

Appointment appointment(String token, {String status = 'requested'}) => Appointment.fromJson({
      'id': token,
      'token': token,
      'business_id': 'b1',
      'business_name': 'Garage',
      'client_name': 'Awa',
      // Jour à venir : la demande n'est pas « Sans réponse »
      'requested_date': '2099-01-10',
      'requested_slot': 'morning',
      'status': status,
      'created_at': '2026-12-02T10:00:00Z',
    });

void main() {
  test('commandes en cours : à payer ou à remettre, pas les terminées', () {
    final s = MySpaceSummary.of(
      orders: [order('a'), order('b', status: 'paid', delivery: 'pending'), order('c', status: 'paid', delivery: 'delivered')],
      requests: const [],
      statuses: const {},
      appointments: const [],
    );
    expect(s.openOrders, 2);
    expect(s.openServices, 0);
    expect(s.opensOnServices, isFalse);
  });

  test('services en cours : suivis pas payés ni annulés, rendez-vous actifs', () {
    final s = MySpaceSummary.of(
      orders: const [],
      requests: [request('t1'), request('t2'), request('t3')],
      statuses: const {
        't1': TrackedStatus(status: ServiceStatus.enCours, label: 'En cours'),
        't2': TrackedStatus(status: ServiceStatus.paye, label: 'Payé'),
        // t3 : statut pas encore lu → en cours
      },
      appointments: [appointment('r1'), appointment('r2', status: 'cancelled')],
    );
    expect(s.openServices, 3);
    expect(s.hasOpen, isTrue);
    // Seul un service est en cours : « Mon espace » s'ouvre sur Services
    expect(s.opensOnServices, isTrue);
  });

  test('une commande en cours : Commandes d’abord', () {
    final s = MySpaceSummary.of(
      orders: [order('a')],
      requests: [request('t1')],
      statuses: const {},
      appointments: const [],
    );
    expect(s.opensOnServices, isFalse);
  });

  test('élément retiré (en attente d’« Annuler ») : plus compté', () {
    final o = order('a');
    final s = MySpaceSummary.of(
      orders: [o],
      requests: [request('t1')],
      statuses: const {},
      appointments: [appointment('r1')],
      removing: {'order:${o.key}', 'request:t1', 'appointment:r1'},
    );
    expect(s.hasOpen, isFalse);
  });
}
