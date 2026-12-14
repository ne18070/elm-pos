import 'package:elm_boutique/data/client_account.dart';
import 'package:elm_boutique/data/local_store.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:elm_boutique/partner/livreur_search.dart';
import 'package:elm_boutique/partner/orders_tab.dart';
import 'package:elm_boutique/partner/partner_models.dart';
import 'package:elm_boutique/partner/partner_widgets.dart';
import 'package:elm_boutique/utils/format.dart';
import 'package:elm_boutique/widgets/call_shop.dart';
import 'package:elm_boutique/widgets/phone_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

PartnerOrder order({String? phone2}) => PartnerOrder.fromJson({
      'id': '0773b7ce-5def-4ca4-bf1d-7ccbcd412896',
      'status': 'paid',
      'total': 5000,
      'amount_paid': 5000,
      'delivery_type': 'delivery',
      'delivery_status': 'assigned',
      'customer_name': 'Awa',
      'customer_phone': '77 123 45 67',
      'customer_phone2': phone2,
    });

void main() {
  group('indicatif', () {
    test('numéro sénégalais sans indicatif : +221 ajouté', () {
      expect(withCountryCode('77 123 45 67'), '+221771234567');
      expect(withCountryCode(' 33-812-34-56 '), '+221338123456');
      expect(withCountryCode('221771234567'), '+221771234567');
      expect(withCountryCode('00221 77 123 45 67'), '+221771234567');
    });

    test('autres pays et saisies ambiguës : laissés tels quels', () {
      expect(withCountryCode('+225 07 08 09 10 11'), '+225 07 08 09 10 11');
      expect(withCountryCode('+33 6 12 34 56 78'), '+33 6 12 34 56 78');
      expect(withCountryCode('07 08 09 10 11'), '07 08 09 10 11');
      expect(withCountryCode('0770809101'), '0770809101');
      expect(withCountryCode('622 12 34 56'), '622 12 34 56');
      expect(withCountryCode('77 123'), '77 123');
      expect(withCountryCode('77 123 45 67 / 70 000 00 00'), '77 123 45 67 / 70 000 00 00');
      expect(withCountryCode(''), '');
    });

    test('déjà complété : inchangé, et même numéro pour le SMS', () {
      const phone = '77 123 45 67';
      final once = withCountryCode(phone);
      expect(withCountryCode(once), once);
      expect(e164Phone(once), e164Phone(phone));
    });

    test('anciens numéros enregistrés : complétés à la lecture', () {
      expect(CustomerDetails.fromJson({'name': 'Awa', 'phone': '771234567'}).phone, '+221771234567');
      final info = BoutiqueInfo.fromJson({'id': 'b', 'name': 'Chez Awa', 'phone': '771234567', 'phone2': ''});
      expect(info.phone, '+221771234567');
      expect(info.phone2, isNull);
    });
  });

  test('second numéro : facultatif, complet et différent du premier', () {
    expect(validateSecondPhone('', '77 123 45 67'), isNull);
    expect(validateSecondPhone('70 000 00 00', '77 123 45 67'), isNull);
    expect(validateSecondPhone('70 00', '77 123 45 67'), isNotNull);
    expect(validateSecondPhone('+221 77 123 45 67', '77 123 45 67'), isNotNull);
  });

  test('second numéro gardé pour la commande suivante', () {
    const details = CustomerDetails(name: 'Awa', phone: '+221771234567', phone2: '+221700000000');
    expect(CustomerDetails.fromJson(details.toJson()).phone2, '+221700000000');
  });

  test('livreur : message et recherche', () {
    final o = order(phone2: '70 000 11 22');
    String message(PartnerOrder o) =>
        livreurWhatsAppMessage(o, shopName: 'Chez Awa', currency: 'XOF', hasAccount: true);
    expect(message(o), contains('2ᵉ numéro : +221700001122'));
    expect(message(order()), isNot(contains('2ᵉ numéro')));
    expect(const LivreurSearch('70 000 11').matchesOrder(o), isTrue);
    expect(const LivreurSearch('70 000 11').matchesOrder(order()), isFalse);
  });

  testWidgets('le champ se complète quand on le quitte', (tester) async {
    final phone = TextEditingController();
    final other = TextEditingController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          PhoneField(controller: phone, decoration: const InputDecoration(labelText: 'A')),
          PhoneField(controller: other, decoration: const InputDecoration(labelText: 'B')),
        ]),
      ),
    ));
    await tester.enterText(find.byType(TextFormField).first, '77 123 45 67');
    expect(phone.text, '77 123 45 67');
    await tester.tap(find.byType(TextFormField).last);
    await tester.pump();
    expect(phone.text, '+221771234567');
    await tester.enterText(find.byType(TextFormField).last, '+225 07 08 09 10 11');
    await tester.tap(find.byType(TextFormField).first);
    await tester.pump();
    expect(other.text, '+225 07 08 09 10 11');
  });

  testWidgets('fiche client : second numéro affiché seulement s’il existe', (tester) async {
    Future<void> show(String? phone2) => tester.pumpWidget(MaterialApp(
          home: Scaffold(body: CustomerContactCard(name: 'Awa', phone: '+221771234567', phone2: phone2)),
        ));
    await show('+221700000000');
    expect(find.text('2ᵉ numéro : +221700000000'), findsOneWidget);
    await show(null);
    expect(find.textContaining('2ᵉ numéro'), findsNothing);
  });

  testWidgets('appeler une boutique à deux numéros : le client choisit', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => callShop(context, '+221771234567', '+221338123456'),
          child: const Text('Appeler'),
        ),
      ),
    ));
    await tester.tap(find.text('Appeler'));
    await tester.pumpAndSettle();
    expect(find.text('+221771234567'), findsOneWidget);
    expect(find.text('+221338123456'), findsOneWidget);
  });
}
