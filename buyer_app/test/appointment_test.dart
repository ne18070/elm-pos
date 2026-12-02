import 'package:elm_boutique/models/appointment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> json({String status = 'requested', String slot = 'exact', String? scheduled}) => {
        'id': 'a1',
        'token': 't1',
        'business_id': 'b1',
        'business_name': 'Garage Ndiaye',
        'client_name': 'Awa',
        'requested_date': '2026-12-10',
        'requested_slot': slot,
        'requested_time': '14:30:00',
        'status': status,
        'scheduled_at': scheduled,
        'created_at': '2026-12-02T10:00:00Z',
      };

  test('lecture et libellés', () {
    final a = Appointment.fromJson(json());
    expect(a.slot, AppointmentSlot.exact);
    expect(a.requestedSlotLabel, '14:30');
    expect(a.statusLabel, 'En attente de réponse');
    expect(a.isOpen, isTrue);
    expect(formatDayLong(a.requestedDate), 'jeudi 10 décembre');
  });

  test('proposition : réponse attendue du client', () {
    final a = Appointment.fromJson(json(status: 'proposed', scheduled: '2099-01-01T09:00:00Z'));
    expect(a.needsClientAnswer, isTrue);
    expect(a.canCancel, isTrue);
  });

  test('créneau large : libellé et heure par défaut', () {
    final a = Appointment.fromJson(json(slot: 'afternoon'));
    expect(a.requestedSlotLabel, 'après-midi');
    expect(a.slot.defaultTime, (14, 0));
  });

  test('aller-retour JSON (stockage local)', () {
    final a = Appointment.fromJson(json(status: 'confirmed', scheduled: '2026-12-10T14:30:00Z'));
    final back = Appointment.fromJson(a.toJson());
    expect(back.token, 't1');
    expect(back.status, 'confirmed');
    expect(back.scheduledAt, a.scheduledAt);
    expect(back.requestedDate, a.requestedDate);
  });
}
