import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:elm_boutique/services/product_status_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Photo de test : dégradé 800 × 600 (paysage, pour vérifier le recadrage)
Future<Uint8List> _photo() async {
  final recorder = ui.PictureRecorder();
  const rect = Rect.fromLTWH(0, 0, 800, 600);
  Canvas(recorder).drawRect(
    rect,
    Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(800, 600), [Colors.orange, Colors.purple]),
  );
  final image = await recorder.endRecording().toImage(800, 600);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  Future<ui.Image> decode(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    return (await codec.getNextFrame()).image;
  }

  testWidgets('visuel 1080 × 1920 avec photo', (tester) async {
    await tester.runAsync(() async {
      final png = await ProductStatusCard.render(
        name: 'Robe wax en coton, coupe ample, taille unique — modèle Awa',
        price: 15000,
        currency: 'XOF',
        shopName: 'Chez Awa Couture',
        shopUrl: 'https://www.elm-app.click/boutique/chez-awa-couture',
        description: 'Tissu wax 100 % coton, cousu main à Dakar. Livraison en 24 h.',
        photo: await _photo(),
        logo: File('assets/logo.png').readAsBytesSync(),
      );
      final out = Platform.environment['STATUS_CARD_OUT'];
      if (out != null) File(out).writeAsBytesSync(png);
      final image = await decode(png);
      expect(image.width, 1080);
      expect(image.height, 1920);
    });
  });

  testWidgets('sans photo ni logo (photo illisible) : visuel quand même', (tester) async {
    await tester.runAsync(() async {
      final png = await ProductStatusCard.render(
        name: 'Savon',
        price: 500,
        currency: 'XOF',
        shopName: 'B',
        shopUrl: 'https://www.elm-app.click/boutique/b',
        photo: Uint8List.fromList([1, 2, 3]),
      );
      final image = await decode(png);
      expect(image.width, 1080);
    });
  });
}
