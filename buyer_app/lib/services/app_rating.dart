import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

/// Note de l'app sur les stores (Google Play / App Store).
///
/// La fenêtre officielle du store (`in_app_review`) est demandée après un moment
/// réussi — commande « Livrée » / « Retirée », prestation « Terminée » / « Payée » —
/// à partir de la 2e réussite vue sur ce téléphone, au plus une fois tous les
/// [cooldown] et une fois par lancement. Le store décide encore s'il l'affiche
/// (quota : 3 fois par an chez Apple) et ne dit jamais si le client a noté.
///
/// Règles des stores, à ne pas casser :
///  * aucune question avant (« Vous aimez l'app ? ») pour n'envoyer que les contents ;
///  * aucune récompense contre une note (points, réduction) ;
///  * jamais derrière un bouton : la fenêtre peut ne pas s'ouvrir. Le bouton du menu
///    (« Noter l'application ») ouvre la fiche du store ([openStore]).
///
/// Android : seulement installée par Google Play — avec l'APK du site, la fenêtre
/// ne s'ouvre pas et la fiche Play n'est pas notable tant que l'app est en test fermé.
class AppRating {
  AppRating._();

  static const _successesKey = 'app_rating_successes';
  static const _lastAskedKey = 'app_rating_last_asked';
  static const _pendingKey = 'app_rating_pending';
  static const _openKey = 'app_rating_open';

  /// Réussites retenues (les plus récentes) : de quoi reconnaître celles déjà comptées
  static const _maxKept = 50;
  static const minSuccesses = 2;
  static const cooldown = Duration(days: 120);

  /// Une réussite vue ici ne peut plus déclencher la demande au-delà : ouvrir pour
  /// la première fois une commande livrée il y a des mois n'est pas un moment réussi.
  static const pendingFor = Duration(days: 30);

  /// Laisse l'écran s'afficher avant la fenêtre du store
  static const _settleDelay = Duration(milliseconds: 1500);

  static bool _askedThisLaunch = false;
  static Future<bool>? _storeInstall;

  /// File des lectures-écritures des listes (réussites, en attente) : deux écrans
  /// qui enregistrent en même temps (« Mon espace » + la commande ouverte par une
  /// notification) écraseraient sinon l'un l'ajout de l'autre.
  static Future<void> _queue = Future<void>.value();

  /// [fallback] en cas d'erreur : appelé sans attendre (unawaited) par les écrans,
  /// un échec d'enregistrement ne doit jamais remonter (ni passer pour un crash).
  static Future<T> _serialized<T>(Future<T> Function() action, T fallback) {
    final result = _queue.then((_) => action()).catchError((Object e) {
      debugPrint('Note de l’app : enregistrement impossible : $e');
      return fallback;
    });
    _queue = result.then<void>((_) {});
    return result;
  }

  /// Règle de décision, sans état : testable
  @visibleForTesting
  static bool shouldAsk({required int successes, required DateTime? lastAsked, required DateTime now}) {
    if (successes < minSuccesses) return false;
    return lastAsked == null || now.difference(lastAsked) >= cooldown;
  }

  /// Clé d'une commande : empreinte de son jeton client (le seul identifiant connu
  /// dès la commande — create_boutique_order ne renvoie pas l'id), sinon son id
  /// (achat d'une boutique liée, sans jeton). Jamais le jeton lui-même, qui ouvre
  /// le code de livraison (migration 220).
  static String? orderKey({String? token, String? id}) {
    if (token != null && token.isNotEmpty) return 'order:${_fingerprint(token)}';
    if (id != null && id.isNotEmpty) return 'order:id:$id';
    return null;
  }

  /// Clé d'une demande : empreinte de son jeton de suivi (qui reste secret). Stable
  /// même si la boutique change de nom, unique même si deux boutiques ont le même.
  static String serviceKey(String trackingToken) => 'service:${_fingerprint(trackingToken)}';

  /// SHA-256 tronqué : ne permet pas de retrouver le jeton
  static String _fingerprint(String token) => sha256.convert(utf8.encode(token)).toString().substring(0, 32);

  /// Installée par un store où l'app peut être notée
  static Future<bool> isStoreInstall() => _storeInstall ??= _detectStoreInstall();

  static Future<bool> _detectStoreInstall() async {
    if (kIsWeb) return false;
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return true;
      case TargetPlatform.android:
        if (AppConfig.isPlayBuild) return true;
        try {
          final package = await PackageInfo.fromPlatform();
          return package.installerStore == AppConfig.playInstaller;
        } catch (_) {
          return false;
        }
      default:
        return false;
    }
  }

  /// Commandes / demandes vues EN COURS sur ce téléphone (passée ici, ou affichée
  /// avant d'être terminée) : seule leur réussite est « vue ici ».
  static Future<void> noteOpen(Iterable<String?> keys) {
    final open = keys.whereType<String>().where((k) => k.isNotEmpty).toSet();
    if (open.isEmpty) return Future.value();
    return _serialized(() async {
      final prefs = await SharedPreferences.getInstance();
      final known = prefs.getStringList(_openKey) ?? const <String>[];
      final added = open.difference(known.toSet());
      if (added.isEmpty) return;
      await prefs.setStringList(_openKey, _lastKept([...known, ...added]));
    }, null);
  }

  /// Retient des réussites ; renvoie le nombre de NOUVELLES (jamais comptées).
  ///
  /// Une nouvelle réussite déjà vue en cours ici ([noteOpen]) reste « en attente »
  /// ([_pendingKey]) jusqu'à ce que l'écran de la commande / demande puisse demander
  /// la note ([noteSuccess]) : une seule chance, rouvrir une commande déjà traitée ne
  /// redemande jamais. Les autres (historique restauré sur un nouveau téléphone,
  /// achats des boutiques liées, suivi ouvert déjà terminé) comptent pour la
  /// 2e réussite sans jamais déclencher la demande : ce ne sont pas des réussites
  /// vues ici.
  static Future<int> recordSuccesses(Iterable<String?> keys) {
    final fresh = keys.whereType<String>().where((k) => k.isNotEmpty).toSet();
    if (fresh.isEmpty) return Future.value(0);
    return _serialized(() => _record(fresh), 0);
  }

  static Future<int> _record(Set<String> fresh) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_successesKey) ?? const <String>[];
    final added = fresh.difference(known.toSet());
    if (added.isEmpty) return 0;
    await prefs.setStringList(_successesKey, _lastKept([...known, ...added]));
    final open = prefs.getStringList(_openKey) ?? const <String>[];
    final seenHere = added.intersection(open.toSet());
    if (seenHere.isNotEmpty) {
      final pending = prefs.getStringList(_pendingKey) ?? const <String>[];
      final since = DateTime.now().millisecondsSinceEpoch;
      await prefs.setStringList(_pendingKey, _lastKept([...pending, for (final k in seenHere) '$k$_sinceMark$since']));
      await prefs.setStringList(_openKey, [...open.where((k) => !seenHere.contains(k))]);
    }
    return added.length;
  }

  /// Retient une réussite (sans demander)
  static Future<int> recordSuccess(String? key) => recordSuccesses([key]);

  static List<String> _lastKept(List<String> keys) =>
      keys.length > _maxKept ? keys.sublist(keys.length - _maxKept) : keys;

  /// Réussite vue sur l'écran de la commande / demande. [reviewPending] : l'avis sur
  /// la boutique reste à donner → on attend son envoi (l'écran se recharge alors et
  /// rappelle ceci) pour ne pas lui superposer la fenêtre du store. Sinon, demande
  /// la note si cette réussite est en attente — une seule chance par réussite.
  static Future<void> noteSuccess(BuildContext context, String? key, {required bool reviewPending}) async {
    if (key == null) return;
    await recordSuccess(key);
    if (reviewPending) return;
    if (await _serialized(() => _takePending(key), false) && context.mounted) await _maybeAsk(context);
  }

  /// Séparateur clé / date de la réussite dans [_pendingKey] (absent des clés)
  static const _sinceMark = '@';

  /// Retire [key] des réussites en attente, et celles qui ont dépassé [pendingFor] ;
  /// vrai si [key] y était depuis moins de [pendingFor]
  static Future<bool> _takePending(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_pendingKey) ?? const <String>[];
    final now = DateTime.now();
    var found = false;
    final kept = <String>[];
    for (final entry in pending) {
      final at = entry.lastIndexOf(_sinceMark);
      final entryKey = at < 0 ? entry : entry.substring(0, at);
      final since = at < 0 ? null : int.tryParse(entry.substring(at + 1));
      final fresh = since != null && now.difference(DateTime.fromMillisecondsSinceEpoch(since)) <= pendingFor;
      if (entryKey == key) {
        found = found || fresh;
      } else if (fresh) {
        kept.add(entry);
      }
    }
    if (kept.length != pending.length) await prefs.setStringList(_pendingKey, kept);
    return found;
  }

  /// Demande la note si c'est le moment. [context] : l'écran du moment réussi —
  /// rien ne s'ouvre s'il a été quitté ou recouvert entre-temps.
  static Future<void> _maybeAsk(BuildContext context) async {
    if (_askedThisLaunch) return;
    try {
      if (!await isStoreInstall()) return;
      final prefs = await SharedPreferences.getInstance();
      final successes = (prefs.getStringList(_successesKey) ?? const <String>[]).length;
      final lastAsked = DateTime.tryParse(prefs.getString(_lastAskedKey) ?? '');
      if (!shouldAsk(successes: successes, lastAsked: lastAsked, now: DateTime.now())) return;

      await Future<void>.delayed(_settleDelay);
      if (_askedThisLaunch || !context.mounted) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;

      // Pris AVANT le moindre await : deux écrans qui arrivent ici en même temps
      // ne demandent pas deux fois.
      _askedThisLaunch = true;
      final review = InAppReview.instance;
      if (!await review.isAvailable()) return;
      await prefs.setString(_lastAskedKey, DateTime.now().toIso8601String());
      await review.requestReview();
    } catch (e) {
      debugPrint('Demande de note impossible : $e');
    }
  }

  /// « Noter l'application » (menu) : fiche du store, où le client laisse son avis
  static Future<void> openStore() async {
    try {
      await InAppReview.instance.openStoreListing(appStoreId: AppConfig.iosAppStoreId);
    } catch (e) {
      debugPrint('Fiche du store impossible à ouvrir : $e');
    }
  }
}
