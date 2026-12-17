// Demande de rendez-vous (migration 185) — vue client (get_appointment) et
// boutique (table appointments).

import '../utils/format.dart';

/// Créneau souhaité par le client
enum AppointmentSlot {
  morning('morning', 'Matin', '8 h – 12 h'),
  afternoon('afternoon', 'Après-midi', '12 h – 17 h'),
  evening('evening', 'Fin de journée', '17 h – 20 h'),
  exact('exact', 'Heure précise', '');

  const AppointmentSlot(this.apiValue, this.label, this.hint);
  final String apiValue;
  final String label;
  final String hint;

  static AppointmentSlot parse(String? value) =>
      AppointmentSlot.values.firstWhere((s) => s.apiValue == value, orElse: () => AppointmentSlot.morning);

  /// Heure proposée par défaut à la boutique pour confirmer
  (int, int) get defaultTime => switch (this) {
        AppointmentSlot.morning => (9, 0),
        AppointmentSlot.afternoon => (14, 0),
        AppointmentSlot.evening => (17, 30),
        AppointmentSlot.exact => (9, 0),
      };

  /// Heure de fin du créneau (« Heure précise » : fin de journée)
  int get endHour => switch (this) {
        AppointmentSlot.morning => 12,
        AppointmentSlot.afternoon => 17,
        AppointmentSlot.evening || AppointmentSlot.exact => 20,
      };
}

/// Il doit rester au moins ce temps dans un créneau d'aujourd'hui pour le proposer
const appointmentSlotMargin = Duration(hours: 1);

/// Une heure précise d'aujourd'hui doit laisser ce délai à l'établissement
const appointmentExactMargin = Duration(minutes: 30);

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Créneau encore possible ce jour-là : un autre jour, toujours ; aujourd'hui,
/// s'il en reste au moins [appointmentSlotMargin] (le matin jusqu'à 11 h).
bool appointmentSlotOpen(AppointmentSlot slot, DateTime day, DateTime now) {
  if (!_sameDay(day, now)) return !day.isBefore(DateTime(now.year, now.month, now.day));
  final end = DateTime(now.year, now.month, now.day, slot.endHour);
  return !now.add(appointmentSlotMargin).isAfter(end);
}

/// Heure précise encore possible : un autre jour, toujours ; aujourd'hui, au moins
/// [appointmentExactMargin] après maintenant
bool appointmentTimeOpen(DateTime day, int hour, int minute, DateTime now) {
  if (!_sameDay(day, now)) return !day.isBefore(DateTime(now.year, now.month, now.day));
  final at = DateTime(now.year, now.month, now.day, hour, minute);
  return !at.isBefore(now.add(appointmentExactMargin));
}

/// Première heure précise possible aujourd'hui, arrondie au quart d'heure suivant
/// (14 h 07 + 30 min → 14 h 45)
DateTime earliestAppointmentTime(DateTime now) {
  final start = now.add(appointmentExactMargin);
  final minute = DateTime(start.year, start.month, start.day, start.hour, start.minute);
  final exact = minute.isBefore(start) ? minute.add(const Duration(minutes: 1)) : minute;
  final extra = (15 - exact.minute % 15) % 15;
  return exact.add(Duration(minutes: extra));
}

/// Premier jour proposé : aujourd'hui tant qu'un créneau y est encore ouvert
DateTime firstAppointmentDay(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  return appointmentSlotOpen(AppointmentSlot.evening, today, now) ? today : today.add(const Duration(days: 1));
}

class Appointment {
  const Appointment({
    required this.id,
    required this.token,
    required this.businessId,
    required this.businessName,
    required this.clientName,
    required this.requestedDate,
    required this.slot,
    required this.status,
    required this.createdAt,
    this.logoUrl,
    this.businessPhone,
    this.serviceName,
    this.clientPhone,
    this.requestedTime,
    this.clientNote,
    this.scheduledAt,
    this.shopMessage,
  });

  factory Appointment.fromJson(Map<String, dynamic> json) => Appointment(
        id: '${json['id']}',
        token: '${json['token'] ?? ''}',
        businessId: '${json['business_id']}',
        businessName: '${json['business_name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        businessPhone: phoneOrNull(json['business_phone'] as String?),
        serviceName: json['service_name'] as String?,
        clientName: '${json['client_name'] ?? ''}',
        clientPhone: phoneOrNull(json['client_phone'] as String?),
        requestedDate: DateTime.tryParse('${json['requested_date']}') ?? DateTime.now(),
        slot: AppointmentSlot.parse(json['requested_slot'] as String?),
        requestedTime: _hhmm(json['requested_time']),
        clientNote: json['client_note'] as String?,
        status: '${json['status'] ?? 'requested'}',
        scheduledAt: DateTime.tryParse('${json['scheduled_at'] ?? ''}')?.toLocal(),
        shopMessage: json['shop_message'] as String?,
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
      );

  static String? _hhmm(Object? value) {
    final v = '${value ?? ''}';
    return v.length >= 5 ? v.substring(0, 5) : null;
  }

  final String id;
  final String token;
  final String businessId;
  final String businessName;
  final String? logoUrl;
  final String? businessPhone;
  final String? serviceName;
  final String clientName;
  final String? clientPhone;
  final DateTime requestedDate;
  final AppointmentSlot slot;

  /// « 14:30 » pour un créneau à heure précise
  final String? requestedTime;
  final String? clientNote;

  /// requested, confirmed, proposed, declined, cancelled, done, no_show
  final String status;
  final DateTime? scheduledAt;
  final String? shopMessage;
  final DateTime createdAt;

  bool get isOpen => status == 'requested' || status == 'proposed' || status == 'confirmed';
  /// Proposition de la boutique à accepter (pas une fois son horaire passé)
  bool get needsClientAnswer => status == 'proposed' && !isExpired(DateTime.now());
  bool get canCancel =>
      isOpen && !isExpired(DateTime.now()) && (scheduledAt == null || scheduledAt!.isAfter(DateTime.now()));

  /// Encore en cours pour le client : ni clos, ni resté sans réponse
  bool get isActive => isOpen && !isExpired(DateTime.now());

  /// Demande restée sans réponse jusqu'à son jour, ou horaire proposé par la
  /// boutique passé sans réponse du client : plus rien à traiter, elle va dans
  /// « Passés » (le jour même, la boutique peut encore répondre). Même règle que
  /// la limite de 3 demandes en attente de request_appointment (migration 246) :
  /// changer les deux ensemble.
  bool isExpired(DateTime now) {
    if (status == 'proposed' && scheduledAt != null) return scheduledAt!.isBefore(now);
    if (status != 'requested' && status != 'proposed') return false;
    final day = DateTime(requestedDate.year, requestedDate.month, requestedDate.day);
    return day.isBefore(DateTime(now.year, now.month, now.day));
  }

  /// Demande à laquelle la boutique doit encore répondre (pastille « Rendez-vous »)
  bool awaitsShop(DateTime now) => status == 'requested' && !isExpired(now);

  /// Libellé à afficher maintenant : « Sans réponse » pour une demande expirée
  String get currentLabel => isExpired(DateTime.now()) ? 'Sans réponse' : statusLabel;

  String get statusLabel => switch (status) {
        'requested' => 'En attente de réponse',
        'confirmed' => 'Confirmé',
        'proposed' => 'Autre horaire proposé',
        'declined' => 'Non disponible',
        'cancelled' => 'Annulé',
        'done' => 'Effectué',
        'no_show' => 'Manqué',
        _ => status,
      };

  /// « Matin », « Heure précise : 14:30 »
  String get requestedSlotLabel =>
      slot == AppointmentSlot.exact && requestedTime != null ? requestedTime! : slot.label.toLowerCase();

  Map<String, Object?> toJson() => {
        'id': id,
        'token': token,
        'business_id': businessId,
        'business_name': businessName,
        'logo_url': logoUrl,
        'business_phone': businessPhone,
        'service_name': serviceName,
        'client_name': clientName,
        'client_phone': clientPhone,
        'requested_date': _date(requestedDate),
        'requested_slot': slot.apiValue,
        'requested_time': requestedTime,
        'client_note': clientNote,
        'status': status,
        'scheduled_at': scheduledAt?.toUtc().toIso8601String(),
        'shop_message': shopMessage,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Jour en toutes lettres : « mardi 3 décembre »
String formatDayLong(DateTime d) {
  const days = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];
  const months = [
    'janvier', 'février', 'mars', 'avril', 'mai', 'juin',
    'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre',
  ];
  return '${days[d.weekday - 1]} ${d.day} ${months[d.month - 1]}';
}

/// « mardi 3 décembre à 14:30 »
String formatWhenLong(DateTime d) =>
    '${formatDayLong(d)} à ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// Date pour l'API (AAAA-MM-JJ)
String apiDate(DateTime d) => _date(d);
