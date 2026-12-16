import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _awa = BoutiqueInfo(id: 'b1', name: 'Chez Awa', currency: 'XOF');
const _garage = BoutiqueInfo(id: 'b2', name: 'Garage Diop', currency: 'XOF');

void main() {
  group('DirectoryVisibility.shows', () {
    DirectoryVisibility state({bool listed = true, bool products = true, bool services = true}) =>
        DirectoryVisibility.fromJson({'listed': listed, 'has_products': products, 'has_services': services});

    test('retirée de l’annuaire, suspendue ou bloquée : masquée', () {
      expect(state(listed: false).shows(VisitKind.boutique), isFalse);
      expect(state(listed: false).shows(VisitKind.service), isFalse);
    });

    test('par type de visite : vitrine sans produit, catalogue sans prestation', () {
      final servicesOnly = state(products: false);
      expect(servicesOnly.shows(VisitKind.boutique), isFalse);
      expect(servicesOnly.shows(VisitKind.service), isTrue);
    });
  });

  group('LocalStore', () {
    late LocalStore store;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      store = LocalStore();
    });

    test('visites masquées gardées sur le téléphone, par boutique et par type', () async {
      final key = LocalStore.visitKey('b1', VisitKind.service);
      expect(key, 'service:b1');
      await store.saveHiddenVisits({key});
      expect(await store.hiddenVisits(), {key});
    });

    test('établissement supprimé : oublié des récents et des favoris', () async {
      await store.rememberBoutique(_awa);
      await store.rememberBoutique(_garage, kind: VisitKind.service);
      await store.addFavorite(_awa, VisitKind.boutique);
      await store.forgetBusinesses({'b1'});
      expect((await store.recentBoutiques()).map((r) => r.id), ['b2']);
      expect(await store.favorites(), isEmpty);
    });
  });
}
