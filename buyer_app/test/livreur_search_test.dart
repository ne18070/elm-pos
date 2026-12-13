import 'package:elm_boutique/partner/livreur_search.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder _order({String? name, String? phone}) => PartnerOrder.fromJson({
      'id': 'abcd1234-0000-0000-0000-000000000000',
      'created_at': '2026-12-13T09:00:00Z',
      'status': 'pending',
      'total': 30000,
      'amount_paid': 0,
      'delivery_type': 'delivery',
      'delivery_status': 'assigned',
      'customer_name': name,
      'customer_phone': phone,
      'items': [],
    });

ClaimableOrder _claimable(String? name) => ClaimableOrder.fromJson({
      'id': 'o2',
      'created_at': '2026-12-13T09:30:00Z',
      'delivery_status': 'pending',
      'total': 135000,
      'customer_name': name,
      'item_count': 3,
    });

void main() {
  test('recherche vide : tout s’affiche', () {
    const search = LivreurSearch('  ');
    expect(search.isEmpty, isTrue);
    expect(search.matchesOrder(_order(name: 'Amsa')), isTrue);
    expect(search.matchesClaimable(_claimable(null)), isTrue);
  });

  test('par nom : sans majuscules ni accents', () {
    expect(const LivreurSearch('amsa').matchesClaimable(_claimable('Amsa Diop')), isTrue);
    expect(const LivreurSearch('gueye').matchesOrder(_order(name: 'Fatou Guèye')), isTrue);
    expect(const LivreurSearch('papis').matchesClaimable(_claimable('Amsa')), isFalse);
  });

  test('par numéro : commandes attribuées filtrées ici, quelle que soit l’écriture', () {
    final order = _order(name: 'Amsa', phone: '+221 77 123 45 67');
    expect(const LivreurSearch('77 123').matchesOrder(order), isTrue);
    expect(const LivreurSearch('771234567').matchesOrder(order), isTrue);
    expect(const LivreurSearch('78 000').matchesOrder(order), isFalse);
  });

  test('par numéro : « À prendre » passe par le serveur à partir de 7 chiffres', () {
    expect(const LivreurSearch('77 123 45').isPhone, isTrue);
    expect(const LivreurSearch('77 123').isPhone, isFalse);
    expect(const LivreurSearch('77 123 45').digits, '7712345');
    // Les commandes à prendre n'ont pas de numéro : jamais filtrées par chiffres ici
    expect(const LivreurSearch('77 123').matchesClaimable(_claimable('Amsa')), isFalse);
  });

  test('par référence de commande', () {
    expect(const LivreurSearch('abcd').matchesOrder(_order(name: 'Amsa')), isTrue);
  });
}
