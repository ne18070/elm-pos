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
}
