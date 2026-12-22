import 'package:elm_boutique/widgets/delivery_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mention de la carte : une seule fois ©, sans « flutter_map »', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ElmMap.attribution())));
    final text = tester.widget<Text>(find.byType(Text)).data!;
    expect(text, ElmMap.attributionText);
    expect(text, isNot(contains('flutter_map')));
    expect(text, contains('OpenStreetMap contributors'));
    expect(text.startsWith('© '), isTrue);
    expect(text.contains('© ©'), isFalse);
  });

  test('lien vers la page de droits du fournisseur de tuiles', () {
    final host = ElmMap.attributionUri.host;
    expect(host, ElmMap.usesMapTiler ? 'www.maptiler.com' : 'www.openstreetmap.org');
  });
}
