import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../config.dart';

/// Initialisation unique de Firebase, partagée par les rapports de plantage
/// (CrashReporting), la mesure d'usage (Analytics) et les notifications (PushService).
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
    } on FirebaseException catch (e) {
      // Android : les builds de la CI portent aussi la configuration dans les
      // ressources (google_app_id…, écrites par configure_platforms.py pour la mesure
      // d'usage), et Firebase s'y initialise avant Dart. Mêmes valeurs, même projet :
      // on garde cette app plutôt que de couper Firebase.
      if (e.code == 'duplicate-app' && Firebase.apps.isNotEmpty) return true;
      error = '$e';
      debugPrint('Firebase indisponible : $e');
      return false;
    } catch (e) {
      error = '$e';
      debugPrint('Firebase indisponible : $e');
      return false;
    }
  }
}
