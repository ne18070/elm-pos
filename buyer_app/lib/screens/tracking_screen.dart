import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/tracking.dart';
import '../services/app_rating.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/review_widgets.dart';

/// Suivi d'une demande — équivalent de la page web /track/[token].
class TrackingScreen extends StatefulWidget {
  const TrackingScreen({
    super.key,
    required this.token,
    required this.repository,
    required this.store,
  });

  final String token;
  final BoutiqueRepository repository;
  final LocalStore store;

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen> {
  TrackingData? _data;
  bool _loading = true;
  String? _error;
  bool _notificationsOn = false;

  /// Ordre arrivé par une boutique liée : déjà notifié via la liaison (le serveur
  /// revérifie le numéro à chaque envoi). Pas d'abonnement au jeton, qui
  /// survivrait à une correction de ce numéro ou à une déliaison.
  bool _fromAccount = false;

  bool _linkTried = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    setState(() {
      _loading = showSpinner;
      _error = null;
    });
    try {
      final data = await widget.repository.tracking(widget.token);
      final entry = await widget.store.rememberTracking(
        TrackedRequest(
          token: widget.token,
          businessName: data.business.name,
          label: data.reference,
          createdAt: DateTime.now(),
        ),
      );
      if (mounted) {
        setState(() {
          _data = data;
          _fromAccount = entry.fromAccount;
        });
        // Note de l'app : prestation vue en cours ici, puis terminée = moment réussi ;
        // si l'avis sur la boutique reste à donner, après son envoi (ce _load-ci
        // revient alors).
        final ratingKey = AppRating.serviceKey(widget.token);
        if (data.isService && (data.status == ServiceStatus.attente || data.status == ServiceStatus.enCours)) {
          unawaited(AppRating.noteOpen([ratingKey]));
        }
        if (data.isService && (data.status == ServiceStatus.termine || data.status == ServiceStatus.paye)) {
          unawaited(AppRating.noteSuccess(context, ratingKey, reviewPending: data.canRate));
        }
      }
      // Ordre créé au comptoir, lien reçu de la boutique : client au numéro
      // vérifié → boutique liée (le serveur exige le même numéro, migration 203).
      // Une fois par écran ; inutile pour un ordre déjà arrivé par une liaison.
      if (!_linkTried && !entry.fromAccount) {
        _linkTried = true;
        unawaited(ClientAccount.instance.linkAfterRequest(LinkSource.tracking, widget.token));
      }
    } on TrackingException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossible de charger le suivi. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _enableNotifications() async {
    final ok = await PushService.instance.subscribe(widget.token);
    if (!mounted) return;
    setState(() => _notificationsOn = ok);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Vous serez prévenu à chaque étape de votre demande.'
              : 'Notifications refusées. Vous pouvez les autoriser dans les réglages du téléphone.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_data?.business.name ?? 'Suivi')),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final data = _data;
    if (data == null) {
      return ErrorView(message: _error ?? 'Suivi introuvable.', onRetry: _load);
    }
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: () => _load(showSpinner: false),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  BoutiqueLogo(url: data.business.logoUrl, size: 52),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(data.reference, style: theme.textTheme.titleMedium),
                        if (data.subject != null)
                          Text(data.subject!, style: theme.textTheme.bodySmall),
                        const SizedBox(height: 6),
                        _StatusChip(data: data),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (data.isService) ...[
            const SizedBox(height: 16),
            _Progress(status: data.status),
          ],
          if (data.items.isNotEmpty) ...[
            const SizedBox(height: 24),
            const SectionTitle('Prestations'),
            _ItemsCard(data: data),
          ],
          if (data.events.isNotEmpty) ...[
            const SizedBox(height: 24),
            const SectionTitle('Historique'),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final event in data.events.reversed)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.history),
                      title: Text(event.label),
                      subtitle: Text(
                        [formatDateTime(event.createdAt), event.actorName]
                            .whereType<String>()
                            .join(' · '),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (data.isService && !PushService.instance.isAvailable) ...[
            const SizedBox(height: 24),
            ListTile(
              leading: const Icon(Icons.notifications_off_outlined),
              title: const Text('Notifications indisponibles'),
              subtitle: Text(PushService.instance.unavailableReason ??
                  'Revenez sur cette page pour suivre l’avancement.'),
            ),
          ],
          if (data.isService && PushService.instance.isAvailable) ...[
            const SizedBox(height: 24),
            _fromAccount
                ? const ListTile(
                    leading: Icon(Icons.notifications_active),
                    title: Text('Notifications activées'),
                    subtitle: Text('App liée à cette boutique : vous êtes prévenu à chaque étape.'),
                  )
                : _notificationsOn
                ? const ListTile(
                    leading: Icon(Icons.notifications_active),
                    title: Text('Notifications activées'),
                    subtitle: Text('Vous serez prévenu à chaque étape.'),
                  )
                : OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _enableNotifications,
                    icon: const Icon(Icons.notifications_outlined),
                    label: const Text('Me prévenir à chaque étape'),
                  ),
          ],
          if (data.canRate) ...[
            const SizedBox(height: 24),
            ReviewForm(
              businessName: data.business.name,
              onSubmit: (rating, comment) async {
                await widget.repository.submitFeedback(widget.token, rating, comment);
                await _load(showSpinner: false);
              },
            ),
          ] else if (data.rating != null) ...[
            const SizedBox(height: 24),
            ReviewThanks(rating: data.rating!),
          ],
          if ((data.business.phone ?? '').isNotEmpty) ...[
            const SizedBox(height: 24),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => launchUrl(
                Uri.parse('https://wa.me/${digitsOnly(data.business.phone!)}'),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(Icons.chat_outlined),
              label: Text('Contacter ${data.business.name}'),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.data});

  final TrackingData data;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = switch (data.status) {
      ServiceStatus.termine || ServiceStatus.paye => (Colors.green.shade100, Colors.green.shade900),
      ServiceStatus.annule => (scheme.errorContainer, scheme.onErrorContainer),
      ServiceStatus.enCours => (scheme.primaryContainer, scheme.onPrimaryContainer),
      _ => (Colors.amber.shade100, Colors.brown.shade900),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(999)),
      child: Text(
        data.statusLabel,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(color: foreground, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Frise attente → en cours → terminé → payé (comme la page web).
class _Progress extends StatelessWidget {
  const _Progress({required this.status});

  final ServiceStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (status == ServiceStatus.annule) {
      return Card(
        margin: EdgeInsets.zero,
        color: scheme.errorContainer,
        child: const ListTile(leading: Icon(Icons.cancel_outlined), title: Text('Demande annulée')),
      );
    }
    final current = ServiceStatus.steps.indexOf(status);
    return Row(
      children: [
        for (final (index, step) in ServiceStatus.steps.indexed) ...[
          Expanded(
            child: Column(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: index <= current ? scheme.primary : scheme.surfaceContainerHighest,
                  child: Icon(
                    index < current ? Icons.check : Icons.circle,
                    size: index < current ? 16 : 8,
                    color: index <= current ? scheme.onPrimary : scheme.outline,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  step.label,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        fontWeight: index == current ? FontWeight.w700 : FontWeight.w400,
                      ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ItemsCard extends StatelessWidget {
  const _ItemsCard({required this.data});

  final TrackingData data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remaining = data.total - data.paid;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            for (final item in data.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(child: Text(item.quantity > 1 ? '${item.name} × ${item.quantity}' : item.name)),
                    Text(formatCurrency(item.total)),
                  ],
                ),
              ),
            const Divider(height: 24),
            Row(
              children: [
                Text('Total', style: theme.textTheme.titleMedium),
                const Spacer(),
                Text(
                  formatCurrency(data.total),
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            if (data.paid > 0) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  const Text('Déjà payé'),
                  const Spacer(),
                  Text(formatCurrency(data.paid)),
                ],
              ),
              if (remaining > 0)
                Row(
                  children: [
                    const Text('Reste à payer'),
                    const Spacer(),
                    Text(formatCurrency(remaining), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}
