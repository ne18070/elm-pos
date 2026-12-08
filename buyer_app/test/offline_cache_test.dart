import 'dart:io';

import 'package:elm_boutique/data/offline_cache.dart';
import 'package:elm_boutique/models/boutique.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late OfflineCache cache;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('elm_offline_');
    cache = OfflineCache(directory: () async => tmp);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('relit la valeur enregistrée avec sa date', () async {
    final before = DateTime.now().subtract(const Duration(seconds: 1));
    await cache.write('products:abc', [
      {'id': 'p1', 'name': 'Pagne', 'price': 5000},
    ]);
    final hit = await cache.read('products:abc');
    expect(hit, isNotNull);
    expect(hit!.data, [
      {'id': 'p1', 'name': 'Pagne', 'price': 5000},
    ]);
    expect(hit.savedAt.isAfter(before), isTrue);
  });

  test('clé absente ou fichier corrompu : null, sans erreur', () async {
    expect(await cache.read('directory:all'), isNull);
    await cache.write('boutique:x', {'id': 'x'});
    final file = File('${tmp.path}/offline/${OfflineCache.fileName('boutique:x')}');
    file.writeAsStringSync('{pas du json');
    expect(await cache.read('boutique:x'), isNull);
  });

  test('remove efface la valeur', () async {
    await cache.write('boutique:ma-boutique', {'id': 'b1'});
    await cache.remove('boutique:ma-boutique');
    expect(await cache.read('boutique:ma-boutique'), isNull);
  });

  test('nom de fichier sûr pour toute clé (slug, accents, slash)', () {
    final name = OfflineCache.fileName('boutique:chez-awa/é?*');
    expect(RegExp(r'^[A-Za-z0-9_-]+\.json$').hasMatch(name), isTrue);
  });

  test('un produit relu du cache se reconstruit comme une ligne Supabase', () async {
    final row = {
      'id': 'p1',
      'name': 'Pagne wax',
      'description': null,
      'price': 7500,
      'image_url': null,
      'stock': 3,
      'track_stock': true,
      'variants': null,
      'category_id': 'c1',
      'category': {'id': 'c1', 'name': 'Tissus', 'color': null, 'sort_order': 1},
    };
    await cache.write('products:b1', [row]);
    final data = (await cache.read('products:b1'))!.data as List;
    final product = BoutiqueProduct.fromJson(Map<String, dynamic>.from(data.first as Map));
    expect(product.name, 'Pagne wax');
    expect(product.price, 7500);
    expect(product.category?.name, 'Tissus');
  });
}
