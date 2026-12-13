import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order({String? livreurId, String? claimId, String status = 'pending', String delivery = 'picking'}) =>
    PartnerOrder.fromJson({
      'id': 'o1',
      'created_at': '2026-12-13T09:00:00Z',
      'status': status,
      'total': 7500,
      'amount_paid': 0,
      'delivery_type': 'delivery',
      'delivery_status': delivery,
      'livreur_id': livreurId,
      'livreur_claim_id': claimId,
      'claim': claimId == null ? null : {'name': 'Moussa'},
      'items': [],
    });

void main() {
  test('✋ en attente d’attribution', () {
    final claimed = _order(claimId: 'l1');
    expect(claimed.hasPendingClaim, isTrue);
    expect(claimed.claimName, 'Moussa');
    expect(_order(claimId: 'l1', livreurId: 'l1').hasPendingClaim, isFalse);
    expect(_order(claimId: 'l1', status: 'cancelled').hasPendingClaim, isFalse);
    expect(_order().hasPendingClaim, isFalse);
  });

  test('commande à prendre (livreur_claimable_orders)', () {
    final c = ClaimableOrder.fromJson({
      'id': 'o2',
      'created_at': '2026-12-13T09:30:00Z',
      'status': 'pending',
      'delivery_status': 'picking',
      'total': 12000,
      'customer_name': 'Demba',
      'delivery_address': 'Ouakam',
      'item_count': 3,
      'cash_on_delivery': true,
      'claimed_by_me': false,
      'claimed_by_other': false,
      'my_open_count': 2,
      'claim_limit': 3,
    });
    expect(c.isPrepared, isTrue);
    expect(c.customerName, 'Demba');
    expect(c.itemCount, 3);
    expect(c.myOpenCount < c.claimLimit, isTrue);
  });
}
