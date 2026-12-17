import 'package:elm_boutique/models/appointment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 17);
  final tomorrow = DateTime(2026, 12, 18);
  final yesterday = DateTime(2026, 12, 16);
  DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 17, hour, minute);

  group('créneaux d’aujourd’hui', () {
    test('ouverts tant qu’il en reste au moins une heure', () {
      expect(appointmentSlotOpen(AppointmentSlot.morning, today, at(10, 59)), isTrue);
      expect(appointmentSlotOpen(AppointmentSlot.morning, today, at(11)), isTrue);
      expect(appointmentSlotOpen(AppointmentSlot.morning, today, at(11, 1)), isFalse);
      expect(appointmentSlotOpen(AppointmentSlot.afternoon, today, at(15)), isTrue);
      expect(appointmentSlotOpen(AppointmentSlot.afternoon, today, at(16, 30)), isFalse);
      expect(appointmentSlotOpen(AppointmentSlot.evening, today, at(19)), isTrue);
      expect(appointmentSlotOpen(AppointmentSlot.evening, today, at(19, 30)), isFalse);
    });

    test('un autre jour : toujours ouverts, jamais dans le passé', () {
      expect(appointmentSlotOpen(AppointmentSlot.morning, tomorrow, at(23)), isTrue);
      expect(appointmentSlotOpen(AppointmentSlot.evening, yesterday, at(8)), isFalse);
    });
  });

  group('heure précise', () {
    test('aujourd’hui : au moins 30 minutes après maintenant', () {
      expect(appointmentTimeOpen(today, 9, 0, at(15)), isFalse);
      expect(appointmentTimeOpen(today, 15, 20, at(15)), isFalse);
      expect(appointmentTimeOpen(today, 15, 30, at(15)), isTrue);
      expect(appointmentTimeOpen(tomorrow, 8, 0, at(23)), isTrue);
      expect(appointmentTimeOpen(yesterday, 15, 0, at(8)), isFalse);
    });

    test('première heure proposée : arrondie au quart d’heure suivant', () {
      expect(earliestAppointmentTime(at(14, 7)), at(14, 45));
      expect(earliestAppointmentTime(at(14, 15)), at(14, 45));
      expect(earliestAppointmentTime(DateTime(2026, 12, 17, 14, 15, 20)), at(15));
      expect(earliestAppointmentTime(at(14, 50)), at(15, 30));
      // La première heure proposée est toujours acceptée
      final now = DateTime(2026, 12, 17, 9, 44, 59);
      final first = earliestAppointmentTime(now);
      expect(appointmentTimeOpen(today, first.hour, first.minute, now), isTrue);
    });
  });

  test('premier jour : aujourd’hui jusqu’à 19 h, ensuite demain', () {
    expect(firstAppointmentDay(at(18, 30)), today);
    expect(firstAppointmentDay(at(19)), today);
    expect(firstAppointmentDay(at(19, 1)), tomorrow);
  });
  group('demandes restées sans réponse', () {
    Appointment appt(String status, DateTime day, {DateTime? scheduledAt}) => Appointment(
          id: 'a',
          token: 't',
          businessId: 'b',
          businessName: 'B',
          clientName: 'Awa',
          requestedDate: day,
          slot: AppointmentSlot.morning,
          status: status,
          createdAt: yesterday,
          scheduledAt: scheduledAt,
        );

    test('demande d’hier : expirée, plus à traiter', () {
      final a = appt('requested', yesterday);
      expect(a.isExpired(at(8)), isTrue);
      expect(a.awaitsShop(at(8)), isFalse);
    });

    test('demande du jour : encore à traiter, même créneau passé', () {
      final a = appt('requested', today);
      expect(a.isExpired(at(18)), isFalse);
      expect(a.awaitsShop(at(18)), isTrue);
    });

    test('horaire proposé passé sans réponse du client : expiré', () {
      expect(appt('proposed', tomorrow, scheduledAt: at(10)).isExpired(at(11)), isTrue);
      expect(appt('proposed', yesterday, scheduledAt: at(15)).isExpired(at(11)), isFalse);
    });

    test('côté client : « Sans réponse », plus d’action ni d’annulation', () {
      final old = DateTime.now().subtract(const Duration(days: 2));
      final request = appt('requested', old);
      expect(request.currentLabel, 'Sans réponse');
      expect(request.isActive, isFalse);
      expect(request.canCancel, isFalse);
      final proposal = appt('proposed', old, scheduledAt: old);
      expect(proposal.needsClientAnswer, isFalse);
      final fresh = appt('proposed', DateTime.now(), scheduledAt: DateTime.now().add(const Duration(days: 1)));
      expect(fresh.needsClientAnswer, isTrue);
      expect(fresh.currentLabel, 'Autre horaire proposé');
    });

    test('un rendez-vous confirmé ou clos n’expire pas', () {
      expect(appt('confirmed', yesterday, scheduledAt: at(9)).isExpired(at(12)), isFalse);
      expect(appt('done', yesterday).isExpired(at(12)), isFalse);
    });
  });
}
