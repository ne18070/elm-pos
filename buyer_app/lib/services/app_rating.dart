import 'dart:async';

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

  /// Réussites retenues (les plus récentes) : de quoi reconnaître celles déjà comptées
  static const _maxKept = 50;
  static const minSuccesses = 2;
  static const cooldown = Duration(days: 120);

  /// Laisse l'écran s'afficher avant la fenêtre du store
  static const _settleDelay = Duration(milliseconds: 1500);

  static bool _askedThisLaunch = false;
  static Future<bool>? _storeInstall;

  /// Règle de décision, sans état : testable
  @visibleForTesting
  static bool shouldAsk({required int successes, required DateTime? lastAsked, required DateTime now}) {
    if (successes < minSuccesses) return false;
    return lastAsked == null || now.difference(lastAsked) >= cooldown;
  }

  /// Clé d'une commande réussie : son id (UUID, pas secret). Jamais le jeton client,
  /// qui ouvre le code de livraison (migration 220).
  static String orderKey(String orderId) => 'order:$orderId';

  /// Clé d'une demande réussie : boutique + numéro (le jeton de suivi reste secret)
  static String serviceKey(String businessName, String reference) => 'service:$businessName|$reference';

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

  /// Retient des réussites ; renvoie le nombre de NOUVELLES (jamais comptées).
  ///
  /// Une nouvelle réussite reste « en attente » ([_pendingKey]) jusqu'à ce que
  /// l'écran de la commande / demande puisse demander la note ([noteSuccess]) :
  /// rouvrir une commande déjà traitée ne redemande jamais. Premier remplissage
  /// (aucune réussite connue sur ce téléphone : installation, compte restauré sur
  /// un nouveau téléphone) = point de départ, compté sans être en attente — ce ne
  /// sont pas des réussites vues ici.
  static Future<int> recordSuccesses(Iterable<String> keys) async {
    final fresh = keys.where((k) => k.isNotEmpty).toSet();
    if (fresh.isEmpty) return 0;
    final prefs = await SharedPreferences.getInstance();
    final baseline = !prefs.containsKey(_successesKey);
    final known = prefs.getStringList(_successesKey) ?? const <String>[];
    final added = fresh.difference(known.toSet());
    if (added.isEmpty) return 0;
    await prefs.setStringList(_successesKey, _lastKept([...known, ...added]));
    if (!baseline) {
      final pending = prefs.getStringList(_pendingKey) ?? const <String>[];
      await prefs.setStringList(_pendingKey, _lastKept([...pending, ...added]));
    }
    return added.length;
  }

  /// Retient une réussite (sans demander)
  static Future<int> recordSuccess(String key) => recordSuccesses([key]);

  static List<String> _lastKept(List<String> keys) =>
      keys.length > _maxKept ? keys.sublist(keys.length - _maxKept) : keys;

  /// Réussite vue sur l'écran de la commande / demande. [reviewPending] : l'avis sur
  /// la boutique reste à donner → on attend son envoi (l'écran se recharge alors et
  /// rappelle ceci) pour ne pas lui superposer la fenêtre du store. Sinon, demande
  /// la note si cette réussite est en attente — une seule chance par réussite.
  static Future<void> noteSuccess(BuildContext context, String key, {required bool reviewPending}) async {
    await recordSuccess(key);
    if (reviewPending) return;
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList(_pendingKey) ?? const <String>[];
    if (!pending.contains(key)) return;
    await prefs.setStringList(_pendingKey, [...pending.where((k) => k != key)]);
    if (context.mounted) await _maybeAsk(context);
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
