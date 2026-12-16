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

  /// Retient des réussites ; renvoie le nombre de NOUVELLES (jamais comptées)
  static Future<int> recordSuccesses(Iterable<String> keys) async {
    final fresh = keys.where((k) => k.isNotEmpty).toSet();
    if (fresh.isEmpty) return 0;
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_successesKey) ?? const <String>[];
    final added = fresh.difference(known.toSet());
    if (added.isEmpty) return 0;
    final next = [...known, ...added];
    await prefs.setStringList(
      _successesKey,
      next.length > _maxKept ? next.sublist(next.length - _maxKept) : next,
    );
    return added.length;
  }

  /// Retient une réussite (sans demander)
  static Future<int> recordSuccess(String key) => recordSuccesses([key]);

  /// Demande la note si c'est le moment. [context] : l'écran du moment réussi —
  /// rien ne s'ouvre s'il a été quitté ou recouvert entre-temps.
  static Future<void> maybeAsk(BuildContext context) async {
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

      final review = InAppReview.instance;
      if (!await review.isAvailable()) return;
      _askedThisLaunch = true;
      await prefs.setString(_lastAskedKey, DateTime.now().toIso8601String());
      await review.requestReview();
    } catch (e) {
      debugPrint('Demande de note impossible : $e');
    }
  }

  /// Retient une réussite puis demande la note si c'est le moment
  static Future<void> recordAndMaybeAsk(BuildContext context, String key) async {
    await recordSuccess(key);
    if (context.mounted) await maybeAsk(context);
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
