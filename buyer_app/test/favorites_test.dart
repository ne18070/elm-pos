import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/models/directory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _awa = BoutiqueInfo(id: 'b1', name: 'Chez Awa', currency: 'XOF', logoUrl: 'https://x/awa.png');
const _garage = BoutiqueInfo(id: 'b2', name: 'Garage Diop', currency: 'XOF');

void main() {
  late LocalStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = LocalStore();
  });

  test('ajout : le dernier favori passe en tête, sans doublon', () async {
    await store.addFavorite(_awa, VisitKind.boutique);
    await store.addFavorite(_garage, VisitKind.service);
    await store.addFavorite(_awa, VisitKind.boutique);
    final favorites = await store.favorites();
    expect(favorites.map((f) => f.id), ['b1', 'b2']);
    expect(await store.isFavorite('b2', VisitKind.service), isTrue);
    // Même établissement, autre vitrine : favori distinct
    expect(await store.isFavorite('b2', VisitKind.boutique), isFalse);
  });

  test('retrait puis « Annuler » : remis à sa place', () async {
    await store.addFavorite(_garage, VisitKind.service);
    await store.addFavorite(_awa, VisitKind.boutique);
    final removed = (await store.favorites())[1];
    expect((await store.removeFavorite('b2', VisitKind.service)).map((f) => f.id), ['b1']);
    final restored = await store.restoreFavorite(removed, 1);
    expect(restored.map((f) => f.id), ['b1', 'b2']);
  });

  test('une visite met à jour le nom et le logo du favori', () async {
    await store.addFavorite(_awa, VisitKind.boutique);
    await store.rememberBoutique(
      const BoutiqueInfo(id: 'b1', name: 'Awa Couture', currency: 'XOF', logoUrl: 'https://x/new.png'),
    );
    final favorite = (await store.favorites()).single;
    expect(favorite.name, 'Awa Couture');
    expect(favorite.logoUrl, 'https://x/new.png');
  });

  test('bloquer une boutique la retire des favoris', () async {
    await store.addFavorite(_awa, VisitKind.boutique);
    await store.blockBusiness(BlockedBusiness(id: 'b1', name: 'Chez Awa', blockedAt: DateTime.now()));
    expect(await store.favorites(), isEmpty);
  });
}
