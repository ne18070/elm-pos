import 'dart:async';

import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/client_account.dart';
import '../services/analytics.dart';
import '../services/push_service.dart';
import '../theme.dart';

/// Réglages et diagnostic des notifications (menu ⋮ › Notifications).
///
/// Dit ce qui bloque sur CE téléphone (version sans Firebase, permission refusée,
/// pas de services Google, batterie) avec l'action qui corrige, puis permet de
/// s'envoyer une notification de test via /api/client-push/test.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key, this.enabledMessage, this.extra});

  /// Texte de la carte quand tout fonctionne (l'espace partenaire parle des alertes
  /// de la boutique, pas du suivi des commandes de l'acheteur)
  final String? enabledMessage;

  /// Réglage propre à l'espace partenaire (résumé du matin), sous les actions
  final Widget? extra;

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _push = PushService.instance;
  PushDiagnosis? _diagnosis;
  bool _busy = false;
  _TestState _test = _TestState.idle;
  String? _testMessage;
  DateTime? _testSentAt;
  AppLifecycleListener? _lifecycle;

  /// Offres et nouveautés d'ELM : null = non proposé (sans compte, hors ligne,
  /// espace partenaire). Jamais activé sans l'accord du client (App Store 4.5.4).
  bool? _news;
  bool _savingNews = false;

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.enabledMessage == null) unawaited(_loadNews());
    // Retour des réglages du téléphone : l'autorisation a pu changer
    _lifecycle = AppLifecycleListener(onResume: _load);
    _push.lastTestReceived.addListener(_onTestReceived);
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _push.lastTestReceived.removeListener(_onTestReceived);
    super.dispose();
  }

  Future<void> _load() async {
    final diagnosis = await _push.diagnose();
    if (mounted) setState(() => _diagnosis = diagnosis);
  }

  Future<void> _loadNews() async {
    final news = await ClientAccount.instance.newsOptIn();
    if (mounted) setState(() => _news = news);
  }

  Future<void> _setNews(bool enabled) async {
    setState(() => _savingNews = true);
    final saved = await ClientAccount.instance.newsOptIn(enabled: enabled);
    if (!mounted) return;
    setState(() {
      _savingNews = false;
      if (saved != null) _news = saved;
    });
    if (saved == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choix non enregistré. Vérifiez votre connexion et réessayez.')),
      );
    }
  }

  void _onTestReceived() {
    final at = _push.lastTestReceived.value;
    final sent = _testSentAt;
    if (at == null || sent == null || at.isBefore(sent) || !mounted) return;
    setState(() {
      _test = _TestState.received;
      _testMessage = 'Notification reçue à ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}. '
          'Tout fonctionne.';
    });
  }

  Future<void> _allow() async {
    setState(() => _busy = true);
    final diagnosis = _diagnosis;
    // Android 13+ / iOS : après un refus, la demande ne s'affiche plus → réglages
    if (diagnosis != null && diagnosis.permissionDenied) {
      await _openNotificationSettings();
    } else {
      await _push.requestPermission();
    }
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _openNotificationSettings() =>
      AppSettings.openAppSettings(type: AppSettingsType.notification);

  Future<void> _sendTest() async {
    setState(() {
      _test = _TestState.sending;
      _testMessage = 'Envoi dans 5 secondes… Vous pouvez quitter l’app pour vérifier '
          'qu’elle arrive aussi app fermée.';
      _testSentAt = DateTime.now();
    });
    final result = await _push.sendTest(delaySeconds: 5);
    if (!mounted || _test == _TestState.received) return;
    setState(() {
      _test = result == 'sent' ? _TestState.sent : _TestState.failed;
      _testMessage = switch (result) {
        'sent' => 'Notification envoyée. Rien reçu dans la minute ? Voir « App fermée, rien ne '
            's’affiche » ci-dessous.',
        'too_soon' => 'Un test vient d’être envoyé. Réessayez dans 30 secondes.',
        'unregistered' => 'Google ne reconnaît plus ce téléphone. Fermez complètement l’app, '
            'rouvrez-la puis réessayez.',
        'not_configured' => 'Le service de notifications est momentanément indisponible. '
            'Réessayez plus tard.',
        'offline' => 'Pas de connexion internet. Vérifiez votre réseau et réessayez.',
        'no_token' => 'Ce téléphone n’est pas encore enregistré. Autorisez les notifications d’abord.',
        _ => 'L’envoi a échoué. Réessayez dans un moment.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.notifications);
    final diagnosis = _diagnosis;
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: SafeArea(
        child: diagnosis == null
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _StatusCard(
                      diagnosis: diagnosis,
                      isAndroid: _isAndroid,
                      enabledMessage: widget.enabledMessage,
                    ),
                    const SizedBox(height: 16),
                    _Checklist(diagnosis: diagnosis, isAndroid: _isAndroid),
                    const SizedBox(height: 16),
                    ..._actions(diagnosis),
                    if (widget.extra != null) ...[
                      const SizedBox(height: 16),
                      widget.extra!,
                    ],
                    if (_news != null) ...[
                      const SizedBox(height: 16),
                      Card(
                        child: SwitchListTile(
                          value: _news!,
                          onChanged: _savingNews ? null : _setNews,
                          title: const Text('Offres et nouveautés'),
                          subtitle: const Text(
                            'Recevoir les offres d’ELM Boutique. Le suivi de vos commandes '
                            'n’est pas concerné.',
                          ),
                        ),
                      ),
                    ],
                    if (_isAndroid && diagnosis.initialized) ...[
                      const SizedBox(height: 24),
                      _BatteryTips(onOpenBattery: () => AppSettings.openAppSettings(
                            type: AppSettingsType.batteryOptimization,
                          ),
                          onOpenNotifications: _openNotificationSettings),
                    ],
                    if (diagnosis.error != null && !diagnosis.ok) ...[
                      const SizedBox(height: 24),
                      Text('Détail technique (à transmettre au support)',
                          style: Theme.of(context).textTheme.labelMedium),
                      const SizedBox(height: 4),
                      SelectableText(
                        diagnosis.error!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  List<Widget> _actions(PushDiagnosis diagnosis) {
    if (!diagnosis.configured || !diagnosis.initialized) return const [];
    if (!diagnosis.permitted) {
      return [
        FilledButton.icon(
          onPressed: _busy ? null : _allow,
          icon: const Icon(Icons.notifications_active_outlined),
          label: Text(diagnosis.permissionDenied
              ? 'Activer dans les réglages du téléphone'
              : 'Autoriser les notifications'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ),
      ];
    }
    if (!diagnosis.hasToken) {
      return [
        OutlinedButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh),
          label: const Text('Vérifier à nouveau'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ),
      ];
    }
    final colors = Theme.of(context).colorScheme;
    return [
      FilledButton.icon(
        onPressed: _test == _TestState.sending ? null : _sendTest,
        icon: _test == _TestState.sending
            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.send_outlined),
        label: const Text('M’envoyer une notification de test'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      ),
      if (_testMessage != null) ...[
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              switch (_test) {
                _TestState.received => Icons.check_circle,
                _TestState.failed => Icons.error_outline,
                _ => Icons.schedule,
              },
              size: 20,
              color: switch (_test) {
                _TestState.received => Theme.of(context).colorScheme.success,
                _TestState.failed => colors.error,
                _ => colors.onSurfaceVariant,
              },
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(_testMessage!)),
          ],
        ),
      ],
    ];
  }
}

enum _TestState { idle, sending, sent, received, failed }

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.diagnosis, required this.isAndroid, this.enabledMessage});

  final PushDiagnosis diagnosis;
  final bool isAndroid;
  final String? enabledMessage;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ok = diagnosis.ok;
    final (title, body) = switch (diagnosis) {
      _ when ok => (
          'Notifications activées',
          enabledMessage ??
              'Vous serez prévenu à chaque étape de vos commandes, demandes et rendez-vous suivis.',
        ),
      PushDiagnosis(configured: false) => (
          'Version de l’app sans notifications',
          'Mettez l’app à jour pour recevoir les notifications.',
        ),
      PushDiagnosis(initialized: false) => (
          'Notifications indisponibles',
          isAndroid
              ? 'Ce téléphone n’a pas pu démarrer le service de notifications de Google.'
              : 'Le service de notifications n’a pas pu démarrer.',
        ),
      _ when !diagnosis.permitted => (
          'Notifications désactivées',
          diagnosis.permissionDenied
              ? 'Elles ont été refusées pour ELM Boutique. Activez-les dans les réglages du téléphone.'
              : 'Autorisez-les pour suivre vos commandes sans ouvrir l’app.',
        ),
      _ when diagnosis.playServicesMissing => (
          'Services Google indisponibles',
          'Ce téléphone n’a pas les services Google Play (ou ils sont désactivés) : '
              'les notifications ne peuvent pas arriver. Le suivi reste visible dans « Mon espace ».',
        ),
      _ => (
          'Téléphone non joignable',
          'Impossible d’enregistrer ce téléphone auprès du service de notifications. '
              'Vérifiez votre connexion internet puis tirez vers le bas pour réessayer.',
        ),
    };
    final tone = ok ? colors.success : colors.error;
    return Card(
      elevation: 0,
      color: tone.withValues(alpha: 0.10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(ok ? Icons.notifications_active : Icons.notifications_off_outlined, color: tone, size: 32),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(body),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Checklist extends StatelessWidget {
  const _Checklist({required this.diagnosis, required this.isAndroid});

  final PushDiagnosis diagnosis;
  final bool isAndroid;

  @override
  Widget build(BuildContext context) {
    final service = isAndroid ? 'Services Google Play' : 'Service Apple';
    final rows = <(String, bool?)>[
      ('Version de l’app compatible', diagnosis.configured),
      ('Service de notifications démarré', diagnosis.configured ? diagnosis.initialized : null),
      ('Autorisation du téléphone', diagnosis.initialized ? diagnosis.permitted : null),
      ('$service : téléphone enregistré', diagnosis.initialized ? diagnosis.hasToken : null),
    ];
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Column(
        children: [
          for (final (label, state) in rows)
            ListTile(
              dense: true,
              leading: Icon(
                switch (state) {
                  true => Icons.check_circle,
                  false => Icons.cancel,
                  null => Icons.remove_circle_outline,
                },
                color: switch (state) {
                  true => Theme.of(context).colorScheme.success,
                  false => colors.error,
                  null => colors.onSurfaceVariant,
                },
              ),
              title: Text(label),
              trailing: state == null ? Text('—', style: TextStyle(color: colors.onSurfaceVariant)) : null,
            ),
        ],
      ),
    );
  }
}

/// Tecno, Infinix, itel, Xiaomi, Oppo… coupent les apps en arrière-plan : la
/// notification n'arrive qu'à l'ouverture de l'app. Seul l'utilisateur peut lever ça.
class _BatteryTips extends StatelessWidget {
  const _BatteryTips({required this.onOpenBattery, required this.onOpenNotifications});

  final VoidCallback onOpenBattery;
  final VoidCallback onOpenNotifications;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('App fermée, rien ne s’affiche ?', style: text.titleSmall),
        const SizedBox(height: 8),
        const Text(
          'Beaucoup de téléphones (Tecno, Infinix, itel, Xiaomi, Oppo, Samsung…) bloquent les '
          'apps fermées pour économiser la batterie. Pour ELM Boutique :\n'
          '• Batterie : choisir « Aucune restriction » (ou « Ne pas optimiser »)\n'
          '• Démarrage automatique : l’activer, si le téléphone le propose\n'
          '• Notifications : toutes les catégories activées, avec son',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onOpenBattery,
              icon: const Icon(Icons.battery_saver_outlined),
              label: const Text('Réglages de batterie'),
            ),
            OutlinedButton.icon(
              onPressed: onOpenNotifications,
              icon: const Icon(Icons.tune),
              label: const Text('Réglages des notifications'),
            ),
          ],
        ),
      ],
    );
  }
}
