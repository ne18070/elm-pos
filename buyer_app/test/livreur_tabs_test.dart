import 'package:elm_boutique/partner/livreur_home.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<LivreurTab, int> counts(int deliver, int claim, int done) =>
      {LivreurTab.deliver: deliver, LivreurTab.claim: claim, LivreurTab.done: done};

  LivreurTab? auto(LivreurTab current, Map<LivreurTab, int> c, {bool picked = false, bool searching = false}) =>
      livreurAutoTab(current: current, counts: c, userPicked: picked, searching: searching);

  test('au chargement : rien à livrer mais des commandes à prendre → « À prendre »', () {
    expect(auto(LivreurTab.deliver, counts(0, 3, 2)), LivreurTab.claim);
  });

  test('des livraisons en cours : on reste sur « À livrer »', () {
    expect(auto(LivreurTab.deliver, counts(1, 3, 0)), isNull);
  });

  test('tout est vide : on ne bouge pas', () {
    expect(auto(LivreurTab.deliver, counts(0, 0, 0)), isNull);
  });

  test('onglet choisi par le livreur : jamais changé hors recherche', () {
    expect(auto(LivreurTab.claim, counts(2, 0, 0), picked: true), isNull);
  });

  test('recherche : l’onglet vide laisse la place à celui qui a des résultats', () {
    expect(auto(LivreurTab.deliver, counts(0, 1, 0), picked: true, searching: true), LivreurTab.claim);
  });
}
