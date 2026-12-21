import 'package:elm_boutique/partner/dashboard_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<String> bounds(StatsPeriod p) => [StatsPeriod.iso(p.start), StatsPeriod.iso(p.end)];

  test('cette semaine : du lundi à aujourd’hui, comparée aux mêmes jours', () {
    final p = StatsPeriod.thisWeek(DateTime(2026, 12, 23, 15)); // mercredi
    expect(bounds(p), ['2026-12-21', '2026-12-24']);
    expect(bounds(p.compareWith!), ['2026-12-14', '2026-12-17']);
  });

  test('lundi, dimanche et changement d’année', () {
    expect(bounds(StatsPeriod.thisWeek(DateTime(2026, 12, 21))), ['2026-12-21', '2026-12-22']);
    final sunday = StatsPeriod.thisWeek(DateTime(2027, 1, 3));
    expect(bounds(sunday), ['2026-12-28', '2027-01-04']);
    expect(bounds(sunday.compareWith!), ['2026-12-21', '2026-12-28']);
  });
}
