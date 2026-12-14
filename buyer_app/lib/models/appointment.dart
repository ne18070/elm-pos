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
  bool get needsClientAnswer => status == 'proposed';
  bool get canCancel => isOpen && (scheduledAt == null || scheduledAt!.isAfter(DateTime.now()));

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
