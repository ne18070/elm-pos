import 'package:elm_boutique/partner/partner_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Écran avec menu latéral, redessiné menu ouvert (pastilles relues)
class _Space extends StatefulWidget {
  const _Space();

  @override
  State<_Space> createState() => _SpaceState();
}

class _SpaceState extends State<_Space> {
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        drawer: Drawer(child: Text(hasScreenBehind(context) ? 'Retour' : 'Voir les boutiques')),
        onDrawerChanged: (_) => setState(() {}),
      );
}

void main() {
  testWidgets('espace servant d’accueil : le menu ouvert ne compte pas comme un écran derrière', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: _Space()));
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();
    // Ce qui trompait le menu
    expect(tester.state<NavigatorState>(find.byType(Navigator)).canPop(), isTrue);
    expect(find.text('Voir les boutiques'), findsOneWidget);
  });

  testWidgets('espace ouvert par-dessus l’annuaire : retour proposé', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('Annuaire')));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => const _Space()));
    await tester.pumpAndSettle();
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pumpAndSettle();
    expect(find.text('Retour'), findsOneWidget);
  });
}
