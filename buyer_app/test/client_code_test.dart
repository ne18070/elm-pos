import 'package:elm_boutique/data/client_account.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PairingCode', () {
    test('code lisible', () {
      final code = PairingCode(code: 'ABCD2345', expiresAt: DateTime(2030));
      expect(code.display, 'ABCD-2345');
    });
  });

  test('ClientOrder : libellé OT + objet', () {
    final order = ClientOrder.fromJson({
      'id': '1',
      'order_number': 42,
      'status': 'en_cours',
      'subject': 'iPhone 12',
      'business_name': 'Atelier',
      'tracking_token': 'abc',
      'created_at': '2026-11-19T10:00:00Z',
    });
    expect(order.label, 'N° 0042 · iPhone 12');
  });
}
