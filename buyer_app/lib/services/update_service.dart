import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';

/// Deux canaux Android, jamais mélangés :
///  * installée depuis Google Play (build ELM_DISTRIBUTION=play, ou installateur
///    com.android.vending) : mises à jour par Play (In-App Updates) — Play interdit
///    toute autre méthode, et sa signature diffère de celle de l'APK du site ;
///  * APK du site : voir ci-dessous.
///
/// APK hors Play Store : aucun store ne met l'app à jour. L'app lit
/// android/latest.json (publié par la CI dans le bucket app-releases) au démarrage
/// et à chaque retour au premier plan, télécharge l'APK de son architecture
/// (empreinte SHA-256 vérifiée) et ouvre l'installateur Android : l'utilisateur n'a
/// qu'à confirmer. Android interdit l'installation silencieuse hors Play Store.
///
/// « Plus tard » : reproposé 24 h après. Version sous min_version : obligatoire.
class UpdateService {
  static const _remindAtKey = 'update_remind_at';
  static const _remindVersionKey = 'update_remind_version';
  static const _remindDelay = Duration(hours: 24);

  /// Pas plus d'une lecture de latest.json par quart d'heure (retours fréquents dans l'app)
  static const _checkEvery = Duration(minutes: 15);
  static DateTime? _lastCheck;
  static bool _busy = false;

  /// Mise à jour trouvée par la dernière vérification, même reportée par
  /// « Plus tard » : affichée en bannière dans les menus latéraux (UpdateBanner)
  /// jusqu'à son installation. Null = à jour ou inconnu (iOS, hors ligne).
  static final ValueNotifier<AvailableUpdate?> available = ValueNotifier(null);

  /// Bouton « Mettre à jour » / « Redémarrer » de la bannière
  static Future<void> installAvailable(BuildContext context) async {
    final update = available.value;
    if (update == null || _busy) return;
    _busy = true;
    try {
      switch (update.kind) {
        case UpdateKind.apk:
          await _install(context, update._release!, mandatory: false);
        case UpdateKind.playReady:
          await InAppUpdate.completeFlexibleUpdate();
        case UpdateKind.play:
          final info = await InAppUpdate.checkForUpdate();
          if (info.installStatus == InstallStatus.downloaded) {
            await InAppUpdate.completeFlexibleUpdate();
          } else if (info.updateAvailability != UpdateAvailability.updateAvailable) {
            available.value = null;
          } else if (info.flexibleUpdateAllowed) {
            if (await InAppUpdate.startFlexibleUpdate() == AppUpdateResult.success) {
              available.value = const AvailableUpdate._(UpdateKind.playReady);
              if (context.mounted) await _promptRestart(context);
            }
          } else if (info.immediateUpdateAllowed) {
            await InAppUpdate.performImmediateUpdate();
          }
      }
    } catch (error) {
      debugPrint('Mise à jour impossible : $error');
    } finally {
      _busy = false;
    }
  }

  static Future<void> checkForUpdate(BuildContext context) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android || _busy) return;
    final now = DateTime.now();
    if (_lastCheck != null && now.difference(_lastCheck!) < _checkEvery) return;
    _lastCheck = now;
    _busy = true;
    try {
      final package = await PackageInfo.fromPlatform();
      if (AppConfig.isPlayBuild || package.installerStore == _playStore) {
        if (context.mounted) await _checkPlay(context, package.version);
        return;
      }
      final release = await _fetchLatest();
      if (release == null) return;
      final current = package.version;
      // Version X.Y.Z et non numéro de build : les APK par architecture (--split-per-abi)
      // ont un versionCode préfixé (arm64 : 2000 + build), différent de latest.json.
      if (compareVersions(release.version, current) <= 0) {
        available.value = null;
        return;
      }
      available.value = AvailableUpdate._(UpdateKind.apk, release);
      final mandatory = release.minVersion != null && compareVersions(current, release.minVersion!) < 0;

      final prefs = await SharedPreferences.getInstance();
      if (!mandatory && prefs.getString(_remindVersionKey) == release.version) {
        final remindAt = DateTime.tryParse(prefs.getString(_remindAtKey) ?? '');
        if (remindAt != null && now.isBefore(remindAt)) return;
      }
      if (!context.mounted) return;

      if (mandatory) {
        // Obligatoire : tant que l'installateur Android n'est pas ouvert (téléchargement
        // annulé, échec, passage par le site…), la fenêtre revient — l'app n'est pas
        // utilisable dans une version qui n'est plus prise en charge.
        while (true) {
          if (!context.mounted) return;
          await _askUpdate(context, release, mandatory: true);
          if (!context.mounted) return;
          if (await _install(context, release, mandatory: true)) return;
        }
      }

      final accepted = await _askUpdate(context, release, mandatory: false);
      if (accepted == true) {
        if (context.mounted) await _install(context, release, mandatory: false);
      } else {
        await prefs.setString(_remindVersionKey, release.version);
        await prefs.setString(_remindAtKey, now.add(_remindDelay).toIso8601String());
      }
    } catch (error) {
      // Hors ligne ou aucune version publiée : on réessaiera au prochain retour dans l'app
      debugPrint('Vérification de mise à jour impossible : $error');
      _lastCheck = null;
    } finally {
      _busy = false;
    }
  }

  static Future<bool?> _askUpdate(BuildContext context, _Release release, {required bool mandatory}) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: !mandatory,
      builder: (context) => PopScope(
        canPop: !mandatory,
        child: AlertDialog(
          title: Text(mandatory ? 'Mise à jour nécessaire' : 'Nouvelle version disponible'),
          content: Text(
            mandatory
                ? 'Cette version d’ELM Boutique n’est plus prise en charge. Installez la version '
                    '${release.version} pour continuer : vos boutiques et vos suivis sont conservés.'
                : 'La version ${release.version} d’ELM Boutique est prête'
                    '${release.sizeLabel == null ? '' : ' (${release.sizeLabel})'}. '
                    'Elle s’installe par-dessus l’app actuelle : vos boutiques et vos suivis sont conservés.',
          ),
          actions: [
            if (!mandatory)
              TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Plus tard')),
            FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Mettre à jour')),
          ],
        ),
      ),
    );
  }

  static const _playStore = 'com.android.vending';

  /// Installée depuis Play : Play propose la mise à jour (sa propre fenêtre), la
  /// télécharge en arrière-plan, puis on propose de redémarrer pour l'appliquer.
  /// Sous min_version (latest.json) : mise à jour immédiate, plein écran, par Play.
  static Future<void> _checkPlay(BuildContext context, String current) async {
    final info = await InAppUpdate.checkForUpdate();
    if (info.installStatus == InstallStatus.downloaded) {
      available.value = const AvailableUpdate._(UpdateKind.playReady);
      if (context.mounted) await _promptRestart(context);
      return;
    }
    if (info.updateAvailability == UpdateAvailability.developerTriggeredUpdateInProgress) {
      // Mise à jour immédiate interrompue (app quittée) : Play la reprend
      if (info.immediateUpdateAllowed) await InAppUpdate.performImmediateUpdate();
      return;
    }
    if (info.updateAvailability != UpdateAvailability.updateAvailable) {
      available.value = null;
      return;
    }
    available.value = const AvailableUpdate._(UpdateKind.play);

    String? minVersion;
    try {
      minVersion = (await _fetchLatest())?.minVersion;
    } catch (_) {
      // latest.json injoignable : mise à jour facultative
    }
    final mandatory = minVersion != null && compareVersions(current, minVersion) < 0;
    if ((mandatory || !info.flexibleUpdateAllowed) && info.immediateUpdateAllowed) {
      final result = await InAppUpdate.performImmediateUpdate();
      // Obligatoire refusée dans la fenêtre de Play : reproposée dès le retour dans
      // l'app, sans attendre le quart d'heure entre deux vérifications
      if (mandatory && result != AppUpdateResult.success) _lastCheck = null;
      return;
    }
    if (!info.flexibleUpdateAllowed) return;

    // « Plus tard » dans la fenêtre de Play : reproposé 24 h après, comme l'APK
    final versionKey = 'play:${info.availableVersionCode ?? ''}';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_remindVersionKey) == versionKey) {
      final remindAt = DateTime.tryParse(prefs.getString(_remindAtKey) ?? '');
      if (remindAt != null && DateTime.now().isBefore(remindAt)) return;
    }
    final result = await InAppUpdate.startFlexibleUpdate();
    if (result == AppUpdateResult.success) {
      available.value = const AvailableUpdate._(UpdateKind.playReady);
      if (context.mounted) await _promptRestart(context);
    } else if (result == AppUpdateResult.userDeniedUpdate) {
      await prefs.setString(_remindVersionKey, versionKey);
      await prefs.setString(_remindAtKey, DateTime.now().add(_remindDelay).toIso8601String());
    }
  }

  /// Mise à jour Play téléchargée : l'appliquer redémarre l'app.
  static Future<void> _promptRestart(BuildContext context) async {
    final restart = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Mise à jour prête'),
        content: const Text(
          'La nouvelle version d’ELM Boutique est téléchargée. Redémarrez l’app pour l’utiliser : '
          'vos boutiques et vos suivis sont conservés.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Plus tard')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Redémarrer')),
        ],
      ),
    );
    if (restart == true) {
      await InAppUpdate.completeFlexibleUpdate();
    } else {
      // Reproposé au prochain retour dans l'app
      _lastCheck = null;
    }
  }

  static Future<_Release?> _fetchLatest() async {
    final bytes = await Supabase.instance.client.storage.from('app-releases').download('android/latest.json');
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map) return null;
    return _Release.fromJson(Map<String, dynamic>.from(json), deviceAbi());
  }

  /// Téléchargement avec progression, puis installateur Android. Renvoie true si
  /// l'installateur a été ouvert.
  static Future<bool> _install(BuildContext context, _Release release, {required bool mandatory}) async {
    final outcome = await showDialog<_InstallOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadDialog(release: release),
    );
    if (!context.mounted) return false;
    switch (outcome) {
      case _InstallOutcome.installerOpened:
        // L'app redémarre une fois installée ; installation refusée dans l'installateur :
        // reproposée au prochain retour dans l'app
        _lastCheck = null;
        return true;
      case _InstallOutcome.canceled:
        // Reproposée au prochain retour dans l'app (obligatoire : tout de suite)
        _lastCheck = null;
        return false;
      case _InstallOutcome.permissionDenied:
      case _InstallOutcome.failed:
      case null:
        final retry = await showDialog<bool>(
          context: context,
          barrierDismissible: !mandatory,
          builder: (context) => AlertDialog(
            title: const Text('Mise à jour interrompue'),
            content: Text(
              outcome == _InstallOutcome.permissionDenied
                  ? 'Autorisez « Installer des applis inconnues » pour ELM Boutique dans les réglages '
                      'du téléphone, puis réessayez. Vous pouvez aussi télécharger la mise à jour depuis le site.'
                  : 'Le téléchargement n’a pas abouti. Vérifiez votre connexion, ou téléchargez la mise à jour '
                      'depuis le site.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Depuis le site')),
              FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Réessayer')),
            ],
          ),
        );
        if (!context.mounted) return false;
        _lastCheck = null;
        if (retry == true) return _install(context, release, mandatory: mandatory);
        if (retry == false) {
          await launchUrl(Uri.parse(AppConfig.downloadPageUrl), mode: LaunchMode.externalApplication);
        }
        return false;
    }
  }
}

/// apk = APK du site à télécharger ; play = proposée par Google Play ;
/// playReady = téléchargée par Play, appliquée au redémarrage
enum UpdateKind { apk, play, playReady }

class AvailableUpdate {
  const AvailableUpdate._(this.kind, [this._release]);

  final UpdateKind kind;
  final _Release? _release;

  /// « 1.4.0 » (APK du site) ; null pour Play, qui ne donne que le numéro de build
  String? get version => _release?.version;

  /// « 32 Mo » si latest.json le donne
  String? get sizeLabel => _release?.sizeLabel;
}

/// Architecture du téléphone, lue dans Platform.version (« … on "android_arm64" ») :
/// détermine l'APK à télécharger parmi ceux publiés par la CI (--split-per-abi).
String deviceAbi([String? platformVersion]) {
  final v = platformVersion ?? (kIsWeb ? '' : Platform.version);
  if (v.contains('android_arm64')) return 'arm64-v8a';
  if (v.contains('android_x64')) return 'x86_64';
  if (v.contains('android_arm')) return 'armeabi-v7a';
  return 'arm64-v8a';
}

class _Release {
  const _Release({required this.version, required this.url, this.minVersion, this.sha256, this.sizeBytes});

  factory _Release.fromJson(Map<String, dynamic> json, String abi) {
    final apks = json['apks'] is Map ? Map<String, dynamic>.from(json['apks'] as Map) : const <String, dynamic>{};
    final forAbi = apks[abi] is Map ? Map<String, dynamic>.from(apks[abi] as Map) : null;
    final file = '${forAbi?['file'] ?? json['apk'] ?? ''}';
    final min = '${json['min_version'] ?? ''}'.trim();
    return _Release(
      version: '${json['version'] ?? ''}',
      url: '${AppConfig.supabaseUrl}/storage/v1/object/public/app-releases/android/$file',
      minVersion: min.isEmpty ? null : min,
      // Anciennes publications sans empreinte : installation sans vérification
      sha256: (forAbi?['sha256'] as String?)?.trim().toLowerCase(),
      sizeBytes: (forAbi?['size_bytes'] ?? json['size_bytes']) as num?,
    );
  }

  final String version;
  final String url;
  final String? minVersion;
  final String? sha256;
  final num? sizeBytes;

  String? get sizeLabel {
    final b = sizeBytes;
    if (b == null || b <= 0) return null;
    return '${(b / (1024 * 1024)).toStringAsFixed(0)} Mo';
  }
}

enum _InstallOutcome { installerOpened, canceled, permissionDenied, failed }

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.release});

  final _Release release;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  StreamSubscription<OtaEvent>? _sub;
  double? _progress;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    try {
      _sub = OtaUpdate()
          .execute(
            widget.release.url,
            destinationFilename: 'elm-boutique-${widget.release.version}.apk',
            sha256checksum: widget.release.sha256,
          )
          .listen(_onEvent, onError: (_) => _close(_InstallOutcome.failed));
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close(_InstallOutcome.failed));
    }
  }

  void _onEvent(OtaEvent event) {
    switch (event.status) {
      case OtaStatus.DOWNLOADING:
        final percent = double.tryParse(event.value ?? '');
        if (mounted && percent != null) setState(() => _progress = (percent / 100).clamp(0, 1));
      case OtaStatus.INSTALLING:
      case OtaStatus.INSTALLATION_DONE:
        _close(_InstallOutcome.installerOpened);
      case OtaStatus.CANCELED:
        _close(_InstallOutcome.canceled);
      case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
        _close(_InstallOutcome.permissionDenied);
      case OtaStatus.ALREADY_RUNNING_ERROR:
        // Un téléchargement est déjà en cours (2e dialogue) : on laisse le premier finir
        _close(_InstallOutcome.canceled);
      case OtaStatus.DOWNLOAD_ERROR:
      case OtaStatus.CHECKSUM_ERROR:
      case OtaStatus.INSTALLATION_ERROR:
      case OtaStatus.INTERNAL_ERROR:
        debugPrint('Mise à jour : ${event.status} ${event.value ?? ''}');
        _close(_InstallOutcome.failed);
    }
  }

  /// Le dialogue ne se ferme qu'une fois : « Annuler » attend OtaUpdate().cancel(),
  /// pendant lequel le plugin peut émettre CANCELED (→ _close). Le widget reste
  /// monté pendant l'animation de fermeture : un 2e pop fermait l'écran en dessous.
  bool _closed = false;

  void _close(_InstallOutcome outcome) {
    if (_closed) return;
    _closed = true;
    _sub?.cancel();
    _sub = null;
    if (mounted) Navigator.of(context).pop(outcome);
  }

  Future<void> _cancel() async {
    try {
      await OtaUpdate().cancel();
    } catch (_) {}
    _close(_InstallOutcome.canceled);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final percent = _progress == null ? null : (_progress! * 100).round();
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Téléchargement de la mise à jour'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 12),
            Text(
              percent == null
                  ? 'Préparation…'
                  : '$percent %${widget.release.sizeLabel == null ? '' : ' de ${widget.release.sizeLabel}'}',
            ),
            const SizedBox(height: 8),
            Text(
              'Android vous demandera ensuite de confirmer l’installation.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [TextButton(onPressed: _cancel, child: const Text('Annuler'))],
      ),
    );
  }
}

/// Compare deux versions « X.Y.Z » : négatif si a < b, 0 si égales, positif si a > b.
/// Un segment absent ou non numérique compte pour 0.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.split('.').map((p) => int.tryParse(p.trim()) ?? 0).toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}
