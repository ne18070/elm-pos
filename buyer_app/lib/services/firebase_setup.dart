import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../config.dart';

/// Initialisation unique de Firebase, partagée par les rapports de plantage
/// (CrashReporting) et les notifications (PushService).
///
/// La configuration vient des --dart-define FIREBASE_* (pas de google-services.json) ;
/// son format est vérifié avant (AppConfig.isPushConfigured) : sur iOS, un App ID
/// invalide fait planter le SDK natif hors d'atteinte d'un try/catch Dart.
class FirebaseSetup {
  static Future<bool>? _ready;

  /// Erreur technique de l'initialisation (écran Notifications, support)
  static String? error;

  /// true si Firebase est prêt ; sans configuration valide, false sans erreur
  static Future<bool> ensure() => _ready ??= _init();

  static Future<bool> _init() async {
    if (!AppConfig.isPushConfigured) return false;
    try {
      await Firebase.initializeApp(
        options: FirebaseOptions(
          apiKey: AppConfig.firebaseApiKey,
          appId: AppConfig.firebaseAppId,
          messagingSenderId: AppConfig.firebaseSenderIdValue,
          projectId: AppConfig.firebaseProjectIdValue,
          iosBundleId: 'com.elmapp.mobile',
        ),
      );
      return true;
    } catch (e) {
      error = '$e';
      debugPrint('Firebase indisponible : $e');
      return false;
    }
  }
}
