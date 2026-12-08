import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Données publiques déjà vues (annuaire, fiche boutique, catalogue), gardées sur le
/// téléphone : l'écran s'affiche tout de suite avec la dernière version connue, puis se
/// rafraîchit — et reste consultable sans réseau.
///
/// Uniquement des lignes publiques telles que renvoyées par Supabase (rien de
/// personnel). Un fichier JSON par clé ; au-delà de [_maxEntries], les plus anciens
/// sont supprimés. Toute erreur de lecture/écriture est ignorée : le cache n'est
/// qu'un accélérateur.
class OfflineCache {
  OfflineCache({Future<Directory> Function()? directory}) : _directoryProvider = directory;

  final Future<Directory> Function()? _directoryProvider;
  Future<Directory>? _dir;

  static const _maxEntries = 60;

  Future<Directory> get _directory => _dir ??= () async {
        final base = await (_directoryProvider?.call() ?? getApplicationSupportDirectory());
        final dir = Directory('${base.path}${Platform.pathSeparator}offline');
        await dir.create(recursive: true);
        return dir;
      }();

  /// Nom de fichier sûr pour n'importe quelle clé (slug, recherche…)
  static String fileName(String key) =>
      '${base64Url.encode(utf8.encode(key)).replaceAll('=', '')}.json';

  Future<File> _file(String key) async =>
      File('${(await _directory).path}${Platform.pathSeparator}${fileName(key)}');

  /// Dernière valeur enregistrée pour [key], avec sa date ; null si absente ou illisible.
  Future<CachedValue?> read(String key) async {
    try {
      final file = await _file(key);
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map || !json.containsKey('data')) return null;
      return CachedValue(
        json['data'],
        DateTime.tryParse('${json['saved_at']}') ?? (await file.lastModified()),
      );
    } catch (e) {
      debugPrint('Cache hors ligne illisible ($key) : $e');
      return null;
    }
  }

  Future<void> write(String key, Object? data) async {
    try {
      final file = await _file(key);
      await file.writeAsString(
        jsonEncode({'saved_at': DateTime.now().toIso8601String(), 'data': data}),
        flush: true,
      );
      await _prune();
    } catch (e) {
      debugPrint('Cache hors ligne non enregistré ($key) : $e');
    }
  }

  Future<void> remove(String key) async {
    try {
      final file = await _file(key);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  int _writesSincePrune = 0;

  Future<void> _prune() async {
    // Le tri des fichiers n'a pas besoin d'être fait à chaque écriture
    if (++_writesSincePrune < 10) return;
    _writesSincePrune = 0;
    final files = (await _directory).listSync().whereType<File>().toList();
    if (files.length <= _maxEntries) return;
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    for (final file in files.skip(_maxEntries)) {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }
}

class CachedValue {
  const CachedValue(this.data, this.savedAt);

  final Object? data;
  final DateTime savedAt;
}

/// Contenu affiché depuis le cache faute de réseau : bandeau « Hors ligne ».
class OfflineSnapshot<T> {
  const OfflineSnapshot(this.value, this.savedAt);

  final T value;
  final DateTime savedAt;
}
