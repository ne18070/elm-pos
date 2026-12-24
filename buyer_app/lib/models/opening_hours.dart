/// Horaires d'ouverture (businesses.opening_hours, migration 264).
///
/// Même règle à trois endroits, à changer ensemble : `_shop_open_at` (SQL), ici,
/// `domain/opening-hours.ts` (web). Tout se compte en minutes depuis lundi 00:00,
/// à l'heure de la BOUTIQUE.
library;

const _dayMinutes = 1440;
const _weekMinutes = 7 * _dayMinutes;

/// Lundi (1) … dimanche (7), comme `DateTime.weekday`
const openingDayNames = ['Lundi', 'Mardi', 'Mercredi', 'Jeudi', 'Vendredi', 'Samedi', 'Dimanche'];

/// « 19 h », « 11 h 30 »
String hourLabel(int minutes) {
  final h = (minutes % _dayMinutes) ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
}

/// Plage d'un jour, en minutes depuis minuit. [to] <= [from] : finit le lendemain ;
/// heures égales = 24 h.
class OpeningRange {
  const OpeningRange(this.from, this.to);

  final int from;
  final int to;

  bool get endsNextDay => to <= from;
  int get length => endsNextDay ? to - from + _dayMinutes : to - from;
  bool get allDay => from == to;

  String get label => allDay ? '24 h/24' : '${hourLabel(from)} – ${hourLabel(to)}';

  /// Coupée en deux : la pause de l'après-midi d'un restaurant (15 h – 19 h), celle du
  /// déjeuner (13 h – 15 h), sinon une heure au milieu. null : trop courte.
  List<OpeningRange>? split() {
    final end = from + length;
    for (final (pause, resume) in const [(15 * 60, 19 * 60), (13 * 60, 15 * 60)]) {
      if (from < pause && end > resume) return [OpeningRange(from, pause), OpeningRange(resume, to)];
    }
    if (length < 180) return null;
    final middle = from + (length - 60) ~/ 120 * 60;
    return [OpeningRange(from, middle % _dayMinutes), OpeningRange((middle + 60) % _dayMinutes, to)];
  }

  Map<String, String> toJson() => {'from': _hhmm(from), 'to': _hhmm(to)};

  static String _hhmm(int m) => '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  static int? _parse(Object? value) {
    final match = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch('$value');
    return match == null ? null : int.parse(match.group(1)!) * 60 + int.parse(match.group(2)!);
  }

  static OpeningRange? fromJson(Object? json) {
    if (json is! Map) return null;
    final from = _parse(json['from']);
    final to = _parse(json['to']);
    return from == null || to == null ? null : OpeningRange(from, to);
  }

  @override
  bool operator ==(Object other) => other is OpeningRange && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

class OpeningHours {
  const OpeningHours(this.days);

  /// Jour ISO (1 lundi … 7 dimanche) → plages ; jour absent = fermé
  final Map<int, List<OpeningRange>> days;

  /// null : non indiqués, ou illisibles (rien n'est alors affiché ni bloqué)
  static OpeningHours? fromJson(Object? json) {
    if (json is! Map) return null;
    final days = <int, List<OpeningRange>>{};
    for (var day = 1; day <= 7; day++) {
      final ranges = json['$day'];
      if (ranges is! List) continue;
      final parsed = [for (final r in ranges) OpeningRange.fromJson(r)].nonNulls.toList()
        ..sort((a, b) => a.from.compareTo(b.from));
      if (parsed.isNotEmpty) days[day] = parsed;
    }
    return days.isEmpty ? null : OpeningHours(days);
  }

  Map<String, Object?> toJson() => {
        for (final e in days.entries)
          if (e.value.isNotEmpty) '${e.key}': [for (final r in e.value) r.toJson()],
      };

  static int _weekMinute(DateTime local) =>
      (local.weekday - 1) * _dayMinutes + local.hour * 60 + local.minute;

  Iterable<({int start, int end})> get _ranges sync* {
    for (final e in days.entries) {
      for (final r in e.value) {
        final start = (e.key - 1) * _dayMinutes + r.from;
        yield (start: start, end: start + r.length);
      }
    }
  }

  /// Fin de la plage qui contient [minute] (en minutes à partir de lui) ; null = fermé
  int? _endAfter(int minute) {
    int? best;
    for (final r in _ranges) {
      for (final m in [minute, minute + _weekMinutes]) {
        if (m >= r.start && m < r.end && (best == null || r.end - m > best)) best = r.end - m;
      }
    }
    return best;
  }

  bool isOpenAt(DateTime local) => _endAfter(_weekMinute(local)) != null;

  /// « Ouvert · ferme à 23 h », « Fermé · ouvre demain à 11 h »
  String statusLabel(DateTime local) {
    if (!isOpenAt(local)) return 'Fermé · ouvre ${nextOpeningLabel(local)}';
    // Plages qui se suivent (jusqu'à minuit, puis dès minuit) : la vraie fermeture
    final now = _weekMinute(local);
    var left = 0;
    for (var end = _endAfter(now); end != null && left < _weekMinutes; end = _endAfter((now + left) % _weekMinutes)) {
      left += end;
    }
    if (left >= _weekMinutes) return 'Ouvert 24 h/24';
    final closing = now + left;
    // Ferme dans plus de 24 h : l'heure seule serait comprise « aujourd'hui »
    return left > _dayMinutes ? 'Ouvert' : 'Ouvert · ferme à ${hourLabel(closing)}';
  }

  /// « à 19 h » (aujourd'hui), « demain à 11 h 30 », « lundi à 11 h »
  String nextOpeningLabel(DateTime local) {
    final now = _weekMinute(local);
    final next = _ranges
        .map((r) => r.start > now ? r.start : r.start + _weekMinutes)
        .reduce((a, b) => a < b ? a : b);
    final day = switch (next ~/ _dayMinutes - now ~/ _dayMinutes) {
      0 => '',
      1 => 'demain ',
      _ => '${openingDayNames[(next ~/ _dayMinutes) % 7].toLowerCase()} ',
    };
    return '$dayà ${hourLabel(next)}';
  }

  /// « 11 h – 15 h, 19 h – 2 h » ou « Fermé »
  String dayLabel(int day) {
    final ranges = days[day] ?? const [];
    return ranges.isEmpty ? 'Fermé' : ranges.map((r) => r.label).join(', ');
  }

  /// Jours consécutifs aux mêmes horaires réunis : « Lun – Sam : 9 h – 19 h »
  String get summary {
    String short(int day) => openingDayNames[day - 1].substring(0, 3);
    final parts = <String>[];
    for (var day = 1; day <= 7;) {
      var last = day;
      while (last < 7 && dayLabel(last + 1) == dayLabel(day)) {
        last++;
      }
      if (days[day] != null) {
        final name = day == 1 && last == 7 ? 'Tous les jours' : (day == last ? short(day) : '${short(day)} – ${short(last)}');
        parts.add('$name : ${dayLabel(day)}');
      }
      day = last + 1;
    }
    return parts.join(' · ');
  }

  /// Deux plages du même jour qui se chevauchent : message à montrer, sinon null
  String? get overlapError {
    for (final e in days.entries) {
      final ranges = [...e.value]..sort((a, b) => a.from.compareTo(b.from));
      for (var i = 1; i < ranges.length; i++) {
        if (ranges[i].from < ranges[i - 1].from + ranges[i - 1].length) {
          return '${openingDayNames[e.key - 1]} : les deux plages se chevauchent. Corrigez les heures.';
        }
      }
    }
    return null;
  }
}

/// Horaires d'une boutique avec son décalage horaire : l'état se lit à l'heure de la
/// boutique, quel que soit le réglage du téléphone.
class ShopOpening {
  const ShopOpening(this.hours, {this.utcOffsetMinutes = 0});

  static ShopOpening? fromJson(Map<String, dynamic> json) {
    final hours = OpeningHours.fromJson(json['opening_hours']);
    return hours == null
        ? null
        : ShopOpening(hours, utcOffsetMinutes: (json['utc_offset_min'] as num?)?.toInt() ?? 0);
  }

  final OpeningHours hours;
  final int utcOffsetMinutes;

  DateTime get _now => DateTime.now().toUtc().add(Duration(minutes: utcOffsetMinutes));

  bool get isOpen => hours.isOpenAt(_now);
  String get statusLabel => hours.statusLabel(_now);
  String get nextOpeningLabel => hours.nextOpeningLabel(_now);
  int get today => _now.weekday;
}
