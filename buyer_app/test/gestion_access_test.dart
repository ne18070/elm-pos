import 'package:elm_boutique/partner/expenses_screen.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerBusiness _business(String role, {Set<String> features = const {}}) =>
    PartnerBusiness(id: 'b1', name: 'Demo', role: role, features: features);

void main() {
  test('réponse du serveur : les droits accordés à un staff comptent', () {
    final access = GestionAccess.fromJson({
      'business_id': 'b1',
      'dashboard': false,
      'view_expenses': true,
      'record_expense': true,
      'delete_expense': false,
    });
    expect(access.viewExpenses, isTrue);
    expect(access.recordExpense, isTrue);
    expect(access.any, isTrue);
  });

  group('sans réponse du serveur : rôles par défaut', () {
    test('gérant : voit et enregistre avec le module Dépenses, ne supprime pas', () {
      final access = GestionAccess.fromRole(_business('manager', features: {'expenses'}));
      expect(access.dashboard, isTrue);
      expect(access.viewExpenses, isTrue);
      expect(access.recordExpense, isTrue);
      expect(access.deleteExpense, isFalse);
    });

    test('Comptabilité seule : voir, pas enregistrer', () {
      final access = GestionAccess.fromRole(_business('owner', features: {'comptabilite'}));
      expect(access.viewExpenses, isTrue);
      expect(access.recordExpense, isFalse);
    });

    test('staff : rien sans droit accordé', () {
      expect(GestionAccess.fromRole(_business('staff', features: {'expenses'})).any, isFalse);
    });
  });
}
