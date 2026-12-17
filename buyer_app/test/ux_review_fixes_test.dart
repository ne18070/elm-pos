import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/my_order.dart';
import 'package:elm_boutique/models/tracking.dart';
import 'package:elm_boutique/utils/server_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

MyOrder _delivery({String status = 'paid', String? deliveryStatus, String? payment}) => MyOrder(
      token: 't1',
      businessName: 'Boutique',
      createdAt: DateTime(2026, 12, 1),
      status: status,
      source: 'boutique',
      deliveryType: 'delivery',
      deliveryStatus: deliveryStatus,
      paymentMethod: payment,
    );

void main() {
  group('frise d’une livraison', () {
    test('étapes suivies de la réception à la remise', () {
      expect(_delivery(deliveryStatus: 'pending').progressIndex, 0);
      expect(_delivery(deliveryStatus: 'picking').progressIndex, 1);
      expect(_delivery(deliveryStatus: 'assigned').progressIndex, 1);
      expect(_delivery(deliveryStatus: 'out_for_delivery').progressIndex, 2);
      expect(_delivery(deliveryStatus: 'delivered').progressIndex, 3);
      // Paiement à la livraison : en route sans être payée
      expect(_delivery(status: 'pending', deliveryStatus: 'out_for_delivery').progressIndex, 2);
    });

    test('pas de frise pour un retrait, un achat en caisse ou une commande annulée', () {
      expect(_delivery().progressSteps, MyOrder.deliverySteps);
      expect(_delivery(status: 'cancelled').progressSteps, isNull);
      final pickup = MyOrder(businessName: 'B', createdAt: DateTime(2026), source: 'boutique', deliveryType: 'pickup');
      expect(pickup.progressSteps, isNull);
      final counter = MyOrder(businessName: 'B', createdAt: DateTime(2026), source: 'pos', deliveryType: 'delivery');
      expect(counter.progressSteps, isNull);
    });
  });

  test('moyen de paiement gardé sur le téléphone et à la relecture du statut', () {
    final saved = MyOrder.fromJson(_delivery(payment: 'mobile_money').toJson());
    expect(saved.paymentMethod, 'mobile_money');
    // Le détail relu par jeton ne connaît pas le moyen choisi : il n'efface rien
    expect(saved.mergedWith(_delivery(deliveryStatus: 'picking')).paymentMethod, 'mobile_money');
    expect(PaymentMethod.parse(saved.paymentMethod), PaymentMethod.mobileMoney);
    expect(PaymentMethod.parse('inconnu'), isNull);
    expect(PaymentMethod.cash.hint(isDelivery: false), contains('en espèces'));
  });

  group('message d’un refus serveur', () {
    String msg(String message, {String? code}) =>
        clientServerMessage(PostgrestException(message: message, code: code), fallback: 'repli');

    test('refus rédigé pour le client : affiché, sans son code', () {
      expect(msg('Ce rendez-vous ne peut plus être annulé.'), 'Ce rendez-vous ne peut plus être annulé.');
      expect(msg('ACCES_REFUSE: rendez-vous introuvable'), 'rendez-vous introuvable');
    });

    test('erreur technique : jamais affichée telle quelle', () {
      expect(msg('permission denied for function client_respond_appointment'), 'repli');
      expect(msg('Could not find the function', code: 'PGRST202'), 'repli');
      expect(msg('JWT expired'), 'repli');
    });
  });

  group('statut des suivis', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('gardé pour les suivis de la liste, oublié pour les autres', () async {
      final store = LocalStore();
      await store.rememberTracking(
        TrackedRequest(token: 'a', businessName: 'Garage', label: 'OT-0001', createdAt: DateTime(2026, 12, 1)),
      );
      await store.saveTrackedStatuses({
        'a': const TrackedStatus(status: ServiceStatus.enCours, label: 'En cours'),
        'inconnu': const TrackedStatus(status: ServiceStatus.paye, label: 'Payé'),
      });
      final statuses = await store.trackedStatuses();
      expect(statuses.keys, ['a']);
      expect(statuses['a']!.status, ServiceStatus.enCours);
      expect(statuses['a']!.isFinal, isFalse);
      expect(const TrackedStatus(status: ServiceStatus.annule, label: '').isFinal, isTrue);
    });
  });
}
