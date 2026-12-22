import 'package:elm_boutique/widgets/drawer_items.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  setUp(AppVersionLabel.resetForTest);

  Future<void> pumpLabel(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: AppVersionLabel())));
    await tester.pumpAndSettle();
  }

  testWidgets('version de l’app en fin de menu, sans le numéro de build', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'ELM Boutique',
      packageName: 'com.elmapp.mobile',
      version: '1.4.2',
      buildNumber: '2057',
      buildSignature: '',
    );
    await pumpLabel(tester);
    expect(find.text('ELM Boutique · version 1.4.2'), findsOneWidget);
    expect(find.textContaining('2057'), findsNothing);
  });

  testWidgets('version illisible : rien d’affiché', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'ELM Boutique',
      packageName: 'com.elmapp.mobile',
      version: '',
      buildNumber: '',
      buildSignature: '',
    );
    await pumpLabel(tester);
    expect(find.textContaining('version'), findsNothing);
  });
}
