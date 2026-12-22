import 'package:elm_boutique/utils/server_message.dart';
import 'package:elm_boutique/widgets/open_external.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  Future<BuildContext> host(WidgetTester tester) async {
    late BuildContext captured;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) {
        captured = context;
        return const SizedBox();
      })),
    ));
    return captured;
  }

  testWidgets('« Appeler » sans téléphonie (aucune app) : le numéro est affiché, pas de plantage', (tester) async {
    final context = await host(tester);
    // Pas de plugin url_launcher en test : même chose qu'aucune application disponible.
    // runAsync : la réponse du canal de plateforme n'arrive pas en temps simulé.
    final opened = await tester.runAsync(() => openExternal(context, Uri(scheme: 'tel', path: '+221771234567')));
    await tester.pump();
    expect(opened, isFalse);
    expect(find.text('Ce téléphone ne peut pas passer d’appel. Numéro : +221771234567'), findsOneWidget);
  });

  testWidgets('lien non ouvert : message donné par l’écran', (tester) async {
    final context = await host(tester);
    await tester.runAsync(
      () => openExternal(context, Uri.parse('https://wa.me/221771234567'), failureMessage: 'Pas de WhatsApp'),
    );
    await tester.pump();
    expect(find.text('Pas de WhatsApp'), findsOneWidget);
  });

  test('erreur technique : jamais montrée au client', () {
    expect(isTechnicalServerError(const PostgrestException(message: 'x', code: 'PGRST202')), isTrue);
    expect(
      isTechnicalServerError(const PostgrestException(message: 'new row violates check constraint "orders_status_check"')),
      isTrue,
    );
    expect(
      clientServerMessage(const PostgrestException(message: 'permission denied for table orders'), fallback: 'Réessayez'),
      'Réessayez',
    );
  });

  test('refus rédigé pour le client : gardé, sans son code', () {
    const refusal = PostgrestException(message: 'PRIX_MODIFIES: Des prix ont changé.');
    expect(isTechnicalServerError(refusal), isFalse);
    expect(clientServerMessage(refusal, fallback: 'Réessayez'), 'Des prix ont changé.');
  });
}
