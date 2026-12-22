import 'dart:typed_data';

import 'package:elm_boutique/utils/product_thumbnail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  const base = 'https://x.supabase.co/storage/v1/object/public/product-images/biz-1';

  group('productThumbUrl (même règle que le web et le script de rattrapage)', () {
    test('photo du bucket : miniature JPEG à côté', () {
      expect(productThumbUrl('$base/1712.jpg'), '$base/1712_thumb.jpg');
      expect(productThumbUrl('$base/1712.PNG'), '$base/1712_thumb.jpg');
      expect(productThumbUrl('$base/1712.jpeg?t=3'), '$base/1712_thumb.jpg');
    });

    test('autre image ou déjà une miniature : pas de miniature', () {
      expect(productThumbUrl('https://exemple.com/photo.jpg'), isNull);
      expect(productThumbUrl('https://x.supabase.co/storage/v1/object/public/business-logos/a.png'), isNull);
      expect(productThumbUrl('$base/1712_thumb.jpg'), isNull);
      expect(productThumbUrl('$base/1712.gif'), isNull);
    });

    test('chemin de stockage', () {
      expect(productThumbPath('biz-1/1712.png'), 'biz-1/1712_thumb.jpg');
    });
  });

  test('miniature : 640 px de large au plus, JPEG, transparence sur fond blanc', () async {
    final source = img.Image(width: 1600, height: 1200, numChannels: 4)
      ..clear(img.ColorRgba8(255, 0, 0, 0));
    final thumb = await makeProductThumbnail(Uint8List.fromList(img.encodePng(source)));
    final decoded = img.decodeJpg(thumb!)!;
    expect(decoded.width, productThumbWidth);
    expect(decoded.height, 480);
    final pixel = decoded.getPixel(10, 10);
    expect(pixel.r, greaterThan(240));
    expect(pixel.g, greaterThan(240));
  });

  test('petite image : jamais agrandie ; image illisible : null', () async {
    final small = img.Image(width: 300, height: 200)..clear(img.ColorRgb8(0, 0, 255));
    final thumb = await makeProductThumbnail(Uint8List.fromList(img.encodeJpg(small)));
    expect(img.decodeJpg(thumb!)!.width, 300);
    expect(await makeProductThumbnail(Uint8List.fromList([1, 2, 3])), isNull);
  });
}
