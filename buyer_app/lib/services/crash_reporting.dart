import 'dart:async';

import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

import '../config.dart';
import 'firebase_setup.dart';

/// Rapports de plantage (Firebase Crashlytics) : chaque erreur non gérée remonte avec
/// le modèle du téléphone, la version d'Android/iOS et de l'app — on voit ce qui casse
/// sur un Tecno ou un Infinix sans attendre qu'un client se plaigne.
///
/// Aucune donnée personnelle : pas de nom, de téléphone ni d'identifiant de compte dans
/// les clés ou les journaux. Désactivé en mode debug et sans configuration Firebase.
class CrashReporting {
  static bool _enabled = false;

  static Future<void> init() async {
    if (kDebugMode || !await FirebaseSetup.ensure()) return;
    try {
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(true);
      await crashlytics.setCustomKey('distribution', AppConfig.distribution);
      // Erreurs du framework (build, layout…) et erreurs asynchrones non attrapées
      FlutterError.onError = crashlytics.recordFlutterFatalError;
      PlatformDispatcher.instance.onError = (error, stack) {
        crashlytics.recordError(error, stack, fatal: true);
        return true;
      };
      _enabled = true;
    } catch (e) {
      debugPrint('Rapports de plantage indisponibles : $e');
    }
  }

  /// Erreur gérée mais anormale (l'app continue) : remontée comme « non fatale ».
  /// Ne pas y envoyer les échecs réseau attendus (hors ligne), ils noieraient le reste.
  static void record(Object error, StackTrace? stack, {required String reason}) {
    debugPrint('$reason : $error');
    if (!_enabled) return;
    unawaited(FirebaseCrashlytics.instance.recordError(error, stack, reason: reason));
  }

  /// Contexte joint au prochain rapport (écran ouvert, mode partenaire…) — sans donnée personnelle
  static void log(String message) {
    if (!_enabled) return;
    unawaited(FirebaseCrashlytics.instance.log(message));
  }

  /// Espace partenaire ouvert ou non : distingue les plantages acheteur / commerçant
  static void setPartnerMode(bool partner) {
    if (!_enabled) return;
    unawaited(FirebaseCrashlytics.instance.setCustomKey('partner', partner));
  }
}
