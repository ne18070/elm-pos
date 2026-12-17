import 'package:elm_boutique/widgets/call_shop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('sans numéro : aucun bouton', (tester) async {
    await tester.pumpWidget(_wrap(const ShopContactButtons(phone: null, phone2: ' ')));
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('avec un numéro (même le second seulement) : Appeler et WhatsApp', (tester) async {
    await tester.pumpWidget(_wrap(const ShopContactButtons(phone: null, phone2: '+221771234567')));
    expect(find.text('Appeler'), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
  });
}
