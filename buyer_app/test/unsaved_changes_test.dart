import 'package:elm_boutique/partner/partner_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Accueil → formulaire protégé par UnsavedChangesScope
Future<void> _openForm(WidgetTester tester, {required bool Function() isDirty}) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => UnsavedChangesScope(
              isDirty: isDirty,
              child: Scaffold(
                appBar: AppBar(title: const Text('Formulaire')),
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Enregistrer'),
                  ),
                ),
              ),
            ),
          )),
          child: const Text('Ouvrir'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Ouvrir'));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byType(BackButton));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('rien de modifié : le retour ferme sans question', (tester) async {
    await _openForm(tester, isDirty: () => false);
    await _back(tester);
    expect(find.text('Ouvrir'), findsOneWidget);
    expect(find.text('Quitter sans enregistrer ?'), findsNothing);
  });

  testWidgets('modifié : « Continuer » reste, « Quitter » ferme', (tester) async {
    await _openForm(tester, isDirty: () => true);
    await _back(tester);
    expect(find.text('Quitter sans enregistrer ?'), findsOneWidget);

    await tester.tap(find.text('Continuer'));
    await tester.pumpAndSettle();
    expect(find.text('Formulaire'), findsOneWidget);

    await _back(tester);
    await tester.tap(find.text('Quitter'));
    await tester.pumpAndSettle();
    expect(find.text('Ouvrir'), findsOneWidget);
  });

  testWidgets('fermeture après enregistrement : pas de question', (tester) async {
    await _openForm(tester, isDirty: () => true);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(find.text('Ouvrir'), findsOneWidget);
    expect(find.text('Quitter sans enregistrer ?'), findsNothing);
  });
}
