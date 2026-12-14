import 'package:elm_boutique/models/loyalty.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  LoyaltyCard card(int balance) => LoyaltyCard.fromJson({
        'business_id': 'b',
        'business_name': 'Salon',
        'balance': balance,
        'total_earned': 300,
        'earn_per': 1000,
        'point_value': 5,
        'min_redeem': 100,
        'next_expiry': '2027-12-31',
        'recent': [
          {'type': 'earn', 'points': 12, 'amount': 12000, 'created_at': '2026-12-01T10:00:00Z'},
        ],
      });

  test('valeur, seuil et dépense restante', () {
    final c = card(60);
    expect(c.value, 300);
    expect(c.canRedeem, isFalse);
    expect(c.missingPoints, 40);
    expect(c.spendToRedeem, 40000);
    expect(c.progress, closeTo(0.6, 1e-9));
    expect(c.recent.single.label, 'Points gagnés');
  });

  test('mouvements : points rendus après une annulation', () {
    String label(String type, int points) => LoyaltyMove(type: type, points: points, createdAt: DateTime(2026)).label;
    expect(label('redeem', -400), 'Points utilisés');
    expect(label('adjust', 400), 'Points rendus');
    expect(label('adjust', -400), 'Points repris');
  });

  test('seuil atteint', () {
    final c = card(150);
    expect(c.canRedeem, isTrue);
    expect(c.missingPoints, 0);
    expect(c.progress, 1);
  });
}
