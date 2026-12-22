import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/crash_reporting.dart';

/// Lecture impossible pour le moment (trousseau iOS / Keystore Android en panne) : la
/// valeur existe peut-être. Ne JAMAIS la remplacer par une nouvelle (un nouveau secret
/// ferait perdre le compte client de ce téléphone) : réessayer plus tard.
class SecureValueUnavailable implements Exception {
  const SecureValueUnavailable();

  @override
  String toString() => 'Lecture sécurisée impossible sur ce téléphone pour le moment. Réessayez.';
}

/// Identifiants qui donnent accès à un compte : le secret du compte client
/// (client_app_secret) et la session de l'espace partenaire (partner_session_v1).
///
/// Avant, ils étaient en clair dans SharedPreferences, copiés par les sauvegardes du
/// téléphone (Google, iCloud) : un téléphone restauré devenait un clone du compte, sans
/// code de transfert ni avis aux autres téléphones. Ils sont maintenant dans le trousseau
/// iOS (cet appareil seulement, jamais synchronisé ni restauré ailleurs) et le Keystore
/// Android (sauvegardes désactivées par tool/configure_platforms.py).
///
/// Règles :
/// * une valeur en clair (ancienne version, ou écriture de secours) est déplacée au
///   premier accès, et effacée seulement une fois relue dans le stockage sécurisé ;
/// * une écriture qui échoue reste en clair (secours) : une valeur n'est jamais perdue ;
/// * une suppression qui échoue laisse une marque vide en clair : la valeur supprimée
///   n'est jamais relue ;
/// * sans le plugin (tests, plateforme non prise en charge) : en clair, comme avant.
class SecureValues {
  SecureValues._();

  static FlutterSecureStorage storage = const FlutterSecureStorage(
    // Par défaut le plugin EFFACE tout à la moindre erreur : une panne passagère du
    // Keystore (certains Android) ferait perdre le compte. Les erreurs remontent ici.
    aOptions: AndroidOptions(resetOnError: false),
    // Disponible après le premier déverrouillage ; jamais copié sur un autre appareil
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  /// Marque de cette installation dans SharedPreferences (effacée à la désinstallation,
  /// contrairement au trousseau iOS)
  static const installedKey = 'secure_values_installed';

  static bool _plainOnly = false;
  static Future<void>? _install;

  /// Remis à zéro pour les tests
  static void resetForTest() {
    _plainOnly = false;
    _install = null;
  }

  static Future<SharedPreferences> _prefs() async {
    final prefs = await SharedPreferences.getInstance();
    await (_install ??= _checkInstall(prefs));
    return prefs;
  }

  /// Nouvelle installation : sur iOS, le trousseau survit à la désinstallation. Ce qu'il
  /// garde d'une installation précédente est effacé, sinon une réinstallation rouvrirait
  /// en silence le compte qu'on croyait quitté en supprimant l'app.
  static Future<void> _checkInstall(SharedPreferences prefs) async {
    if (prefs.getBool(installedKey) ?? false) return;
    try {
      await storage.deleteAll();
      await prefs.setBool(installedKey, true);
    } on MissingPluginException {
      _plainOnly = true;
    } catch (error, stack) {
      // Effacement impossible : rien ne va dans le trousseau pendant ce lancement (il ne
      // contient que l'ancienne installation), nouvel essai au prochain lancement
      _plainOnly = true;
      CrashReporting.record(error, stack, reason: 'Stockage sécurisé : nouvelle installation');
    }
  }

  /// null : aucune valeur. [SecureValueUnavailable] : peut-être une valeur, illisible
  /// pour le moment.
  static Future<String?> read(String key) async {
    final prefs = await _prefs();
    final plain = prefs.getString(key);
    if (_plainOnly) return (plain == null || plain.isEmpty) ? null : plain;
    if (plain != null) {
      if (plain.isEmpty) {
        // Supprimée, mais le stockage sécurisé n'avait pas pu l'effacer
        await _deleteSecure(prefs, key);
        return null;
      }
      await _moveToSecure(prefs, key, plain);
      return plain;
    }
    try {
      return await storage.read(key: key);
    } on MissingPluginException {
      _plainOnly = true;
      return null;
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Stockage sécurisé : lecture');
      throw const SecureValueUnavailable();
    }
  }

  static Future<void> write(String key, String value) async {
    final prefs = await _prefs();
    if (!_plainOnly) {
      try {
        await storage.write(key: key, value: value);
        await prefs.remove(key);
        return;
      } on MissingPluginException {
        _plainOnly = true;
      } catch (error, stack) {
        CrashReporting.record(error, stack, reason: 'Stockage sécurisé : écriture');
      }
    }
    // Secours : la valeur n'est jamais perdue (déplacée au prochain accès réussi)
    await prefs.setString(key, value);
  }

  static Future<void> delete(String key) async {
    final prefs = await _prefs();
    if (_plainOnly) {
      await prefs.remove(key);
      return;
    }
    // Marque d'abord : si l'effacement sécurisé échoue, la valeur n'est plus relue
    await prefs.setString(key, '');
    await _deleteSecure(prefs, key);
  }

  static Future<void> _deleteSecure(SharedPreferences prefs, String key) async {
    try {
      await storage.delete(key: key);
      await prefs.remove(key);
    } on MissingPluginException {
      _plainOnly = true;
      await prefs.remove(key);
    } catch (error, stack) {
      // La marque reste : nouvel essai au prochain accès
      CrashReporting.record(error, stack, reason: 'Stockage sécurisé : suppression');
    }
  }

  static Future<void> _moveToSecure(SharedPreferences prefs, String key, String value) async {
    try {
      await storage.write(key: key, value: value);
      // Effacée en clair seulement une fois relue : jamais perdue en route
      if (await storage.read(key: key) == value) await prefs.remove(key);
    } on MissingPluginException {
      _plainOnly = true;
    } catch (error, stack) {
      // Reste en clair : nouvel essai au prochain accès
      CrashReporting.record(error, stack, reason: 'Stockage sécurisé : migration');
    }
  }
}
