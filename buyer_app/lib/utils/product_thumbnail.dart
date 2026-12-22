import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Miniature des photos produit : même règle que le web (services/supabase/storage.ts)
/// (pages boutique : renderer/lib/product-thumb.ts) et le script de rattrapage
/// (scripts/backfill-product-thumbs.mjs). À changer ensemble.
///
/// `<établissement>/<horodatage>.<ext>` → `<établissement>/<horodatage>_thumb.jpg`, dans
/// le même bucket public product-images. Les listes et grilles chargent la miniature
/// (quelques dizaines de Ko) au lieu de la photo entière (jusqu'à plusieurs Mo pour une
/// photo envoyée depuis le web avant la compression) : c'est le forfait mobile du client.
const productThumbWidth = 640;
const productThumbQuality = 75;
const _bucketMarker = '/storage/v1/object/public/product-images/';
final _imageExt = RegExp(r'\.(jpe?g|png|webp)$', caseSensitive: false);

/// URL de la miniature d'une photo du bucket product-images ; null pour une autre image
/// (lien externe, autre bucket) ou une URL qui est déjà une miniature.
String? productThumbUrl(String url) {
  if (!url.contains(_bucketMarker)) return null;
  final query = url.indexOf('?');
  final path = query < 0 ? url : url.substring(0, query);
  if (path.endsWith('_thumb.jpg') || !_imageExt.hasMatch(path)) return null;
  return path.replaceFirst(_imageExt, '_thumb.jpg');
}

/// Chemin de stockage de la miniature d'une photo (même règle que [productThumbUrl])
String productThumbPath(String path) => path.replaceFirst(_imageExt, '_thumb.jpg');

/// Miniature JPEG (640 px de large au plus, fond blanc sous la transparence d'un PNG).
/// Dans un isolate : décoder une photo de 1600 px bloquerait l'écran. null si l'image
/// est illisible (la photo est alors envoyée seule, les listes chargent la photo entière).
Future<Uint8List?> makeProductThumbnail(Uint8List bytes) => compute(_thumbnail, bytes);

Uint8List? _thumbnail(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final oriented = img.bakeOrientation(decoded);
  final resized = oriented.width > productThumbWidth
      ? img.copyResize(oriented, width: productThumbWidth, interpolation: img.Interpolation.average)
      : oriented;
  final flat = resized.hasAlpha
      ? img.compositeImage(
          img.Image(width: resized.width, height: resized.height)..clear(img.ColorRgb8(255, 255, 255)),
          resized,
        )
      : resized;
  return Uint8List.fromList(img.encodeJpg(flat, quality: productThumbQuality));
}
