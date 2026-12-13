import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/appointment.dart';
import 'partner_alert_cleanup.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';
import 'service_orders_tab.dart';

StatusTone appointmentTone(String status) => switch (status) {
      'requested' => StatusTone.warning,
      'proposed' => StatusTone.info,
      'confirmed' => StatusTone.success,
      'declined' || 'no_show' => StatusTone.danger,
      _ => StatusTone.neutral,
    };

/// Onglet « Atelier » : ordres de travail et demandes de rendez-vous, au choix.
/// Une pastille signale les demandes en attente de réponse.
class PartnerWorkshopTab extends StatefulWidget {
  const PartnerWorkshopTab({
    super.key,
    required this.repository,
    required this.business,
    this.onPendingCount,
    this.initialAppointments = false,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Demandes de rendez-vous à traiter (pastille de l'onglet)
  final ValueChanged<int>? onPendingCount;

  /// Ouvert sur « Rendez-vous » (alerte touchée)
  final bool initialAppointments;

  @override
  State<PartnerWorkshopTab> createState() => _PartnerWorkshopTabState();
}

class _PartnerWorkshopTabState extends State<PartnerWorkshopTab> {
  late bool _appointments = widget.initialAppointments;

  @override
  void didUpdateWidget(PartnerWorkshopTab old) {
    super.didUpdateWidget(old);
    if (widget.initialAppointments && !old.initialAppointments) _appointments = true;
  }
  int _pending = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(value: false, label: Text('Ordres de travail')),
                ButtonSegment(
                  value: true,
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Rendez-vous'),
                      if (_pending > 0) ...[const SizedBox(width: 6), Badge(label: Text('$_pending'))],
                    ],
                  ),
                ),
              ],
              selected: {_appointments},
              onSelectionChanged: (s) => setState(() => _appointments = s.first),
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _appointments ? 1 : 0,
            children: [
              PartnerServiceOrdersTab(repository: widget.repository, business: widget.business),
              PartnerAppointmentsTab(
                repository: widget.repository,
                business: widget.business,
                onPendingCount: (n) {
                  if (mounted && n != _pending) setState(() => _pending = n);
                  widget.onPendingCount?.call(n);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

enum _Filter { toHandle, upcoming, past }

/// Demandes de rendez-vous : à traiter (demandes, propositions sans réponse),
/// à venir (confirmés), passés. Chaque réponse prévient le client.
class PartnerAppointmentsTab extends StatefulWidget {
  const PartnerAppointmentsTab({super.key, required this.repository, required this.business, this.onPendingCount});

  final PartnerRepository repository;
  final PartnerBusiness business;
  final ValueChanged<int>? onPendingCount;

  @override
  State<PartnerAppointmentsTab> createState() => _PartnerAppointmentsTabState();
}

class _PartnerAppointmentsTabState extends State<PartnerAppointmentsTab> with AutomaticKeepAliveClientMixin {
  List<Appointment> _items = [];
  bool _loading = true;
  String? _error;
  _Filter _filter = _Filter.toHandle;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final items = await widget.repository.appointments(widget.business.id);
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
      widget.onPendingCount?.call(items.where((a) => a.status == 'requested').length);
      // Demandes auxquelles la boutique a répondu : alertes retirées de la barre
      unawaited(PartnerAlertCleanup.sweep(widget.repository));
    } on PostgrestException catch (e) {
      if (!mounted) return;
      // Table absente : migration 185 pas encore appliquée
      setState(() => _error = e.code == '42P01'
          ? 'Les rendez-vous ne sont pas encore activés pour votre compte.'
          : 'Impossible de charger les rendez-vous. Vérifiez votre connexion.');
    } catch (_) {
      if (!mounted) return;
      if (silent) {
        showPartnerToast(context, 'Actualisation impossible. Vérifiez votre connexion.');
      } else {
        setState(() => _error = 'Impossible de charger les rendez-vous. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Appointment> get _visible {
    final now = DateTime.now();
    final list = switch (_filter) {
      _Filter.toHandle => _items.where((a) => a.status == 'requested' || a.status == 'proposed').toList()
        ..sort((a, b) => a.requestedDate.compareTo(b.requestedDate)),
      _Filter.upcoming => _items
          .where((a) => a.status == 'confirmed' && (a.scheduledAt == null || a.scheduledAt!.isAfter(now.subtract(const Duration(hours: 2)))))
          .toList()
        ..sort((a, b) => (a.scheduledAt ?? a.requestedDate).compareTo(b.scheduledAt ?? b.requestedDate)),
      _Filter.past => _items
          .where((a) => !(a.status == 'requested' || a.status == 'proposed') &&
              !(a.status == 'confirmed' && (a.scheduledAt == null || a.scheduledAt!.isAfter(now.subtract(const Duration(hours: 2))))))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
    };
    return list;
  }

  Future<void> _open(Appointment a) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AppointmentSheet(repository: widget.repository, appointment: a),
    );
    if (changed == true && mounted) await _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('Réessayer')),
            ],
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final visible = _visible;
    final toHandle = _items.where((a) => a.status == 'requested').length;
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Wrap, pas de défilement horizontal : un balayage sur les filtres change
          // d'onglet de l'espace partenaire au lieu d'être capté par la rangée
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(toHandle > 0 ? 'À traiter ($toHandle)' : 'À traiter'),
                    selected: _filter == _Filter.toHandle,
                    onSelected: (_) => setState(() => _filter = _Filter.toHandle),
                  ),
                  ChoiceChip(
                    label: const Text('À venir'),
                    selected: _filter == _Filter.upcoming,
                    onSelected: (_) => setState(() => _filter = _Filter.upcoming),
                  ),
                  ChoiceChip(
                    label: const Text('Passés'),
                    selected: _filter == _Filter.past,
                    onSelected: (_) => setState(() => _filter = _Filter.past),
                  ),
                ],
              ),
            ),
          ),
          if (visible.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: PartnerEmptyState(
                icon: Icons.event_note_outlined,
                message: switch (_filter) {
                  _Filter.toHandle => 'Aucune demande en attente. Vos clients demandent un rendez-vous '
                      'depuis votre page de prestations dans l’app ELM Boutique.',
                  _Filter.upcoming => 'Aucun rendez-vous confirmé à venir.',
                  _Filter.past => 'Aucun rendez-vous passé.',
                },
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 24),
              sliver: SliverList.separated(
                itemCount: visible.length,
                separatorBuilder: (_, __) => const Divider(indent: 16),
                itemBuilder: (context, index) {
                  final a = visible[index];
                  final when = a.scheduledAt != null && (a.status == 'confirmed' || a.status == 'proposed')
                      ? formatWhenLong(a.scheduledAt!)
                      : '${formatDayLong(a.requestedDate)}, ${a.requestedSlotLabel}';
                  return ListTile(
                    onTap: () => _open(a),
                    title: Text(a.clientName, style: theme.textTheme.titleMedium),
                    subtitle: Text(
                      [when, if ((a.serviceName ?? '').isNotEmpty) a.serviceName!].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: StatusChip(label: a.statusLabel, tone: appointmentTone(a.status)),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Réponse à une demande : confirmer (heure), proposer une autre heure, refuser ;
/// pour un rendez-vous confirmé passé : effectué ou client absent.
class _AppointmentSheet extends StatefulWidget {
  const _AppointmentSheet({required this.repository, required this.appointment});

  final PartnerRepository repository;
  final Appointment appointment;

  @override
  State<_AppointmentSheet> createState() => _AppointmentSheetState();
}

class _AppointmentSheetState extends State<_AppointmentSheet> {
  late final Appointment a = widget.appointment;
  late DateTime _date = a.scheduledAt ?? a.requestedDate;
  late TimeOfDay _time = a.scheduledAt != null
      ? TimeOfDay.fromDateTime(a.scheduledAt!)
      : _initialTime();
  final _message = TextEditingController();
  bool _busy = false;

  TimeOfDay _initialTime() {
    final exact = a.requestedTime;
    if (a.slot == AppointmentSlot.exact && exact != null) {
      final parts = exact.split(':');
      return TimeOfDay(hour: int.tryParse(parts[0]) ?? 9, minute: int.tryParse(parts[1]) ?? 0);
    }
    final (h, m) = a.slot.defaultTime;
    return TimeOfDay(hour: h, minute: m);
  }

  DateTime get _scheduled => DateTime(_date.year, _date.month, _date.day, _time.hour, _time.minute);

  /// Horaire déjà passé : ni confirmable ni proposable (comme le dashboard web)
  bool get _isPast => _scheduled.isBefore(DateTime.now());

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(today) ? today : _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 120)),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _act(String action) async {
    if (action == 'decline') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Refuser cette demande ?'),
          content: Text("${a.clientName} sera prévenu que le rendez-vous n'est pas possible. "
              'La demande sera close.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Retour')),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: const Text('Refuser la demande'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      await widget.repository.respondAppointment(
        a.id,
        action,
        scheduledAt: action == 'confirm' || action == 'propose' ? _scheduled : null,
        message: _message.text.trim().isEmpty ? null : _message.text.trim(),
      );
      if (!mounted) return;
      showPartnerToast(context, switch (action) {
        'confirm' => 'Rendez-vous confirmé, le client est prévenu',
        'propose' => 'Proposition envoyée au client',
        'decline' => 'Demande refusée, le client est prévenu',
        'done' => 'Rendez-vous marqué effectué',
        _ => 'Client marqué absent',
      });
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canAnswer = a.status == 'requested' || a.status == 'proposed' || a.status == 'confirmed';
    final canClose = a.status == 'confirmed';
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(a.clientName, style: theme.textTheme.titleLarge)),
                StatusChip(label: a.statusLabel, tone: appointmentTone(a.status)),
              ],
            ),
            const SizedBox(height: 8),
            CustomerContactCard(name: a.clientName, phone: a.clientPhone ?? ''),
            const SizedBox(height: 12),
            Text('Demande : ${formatDayLong(a.requestedDate)}, ${a.requestedSlotLabel}', style: theme.textTheme.bodyLarge),
            if ((a.serviceName ?? '').isNotEmpty) Text('Prestation : ${a.serviceName}', style: theme.textTheme.bodyMedium),
            if ((a.clientNote ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('« ${a.clientNote} »', style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
            ],
            if (canAnswer) ...[
              const Divider(height: 28),
              Text('Heure du rendez-vous', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _pickDate,
                      icon: const Icon(Icons.calendar_today_outlined, size: 18),
                      label: Text(formatDayLong(_date), overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pickTime,
                    icon: const Icon(Icons.schedule_rounded, size: 18),
                    label: Text(_time.format(context)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _message,
                maxLength: 300,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Message au client (optionnel)',
                  hintText: 'Ex : prévoir 1 h, apportez la carte grise…',
                ),
              ),
              const SizedBox(height: 4),
              if (_isPast)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Cet horaire est déjà passé : choisissez une date et une heure à venir.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              FilledButton(
                onPressed: _busy || _isPast ? null : () => _act('confirm'),
                child: Text('Confirmer ${formatWhenLong(_scheduled)}'),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (a.status != 'confirmed')
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _busy || _isPast ? null : () => _act('propose'),
                        child: const Text('Proposer cet horaire'),
                      ),
                    ),
                  if (a.status != 'confirmed') const SizedBox(width: 8),
                  if (a.status != 'confirmed')
                    Expanded(
                      child: TextButton(
                        onPressed: _busy ? null : () => _act('decline'),
                        style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                        child: const Text('Refuser'),
                      ),
                    ),
                ],
              ),
            ],
            if (canClose) ...[
              const Divider(height: 28),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _act('done'),
                      child: const Text('Effectué'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextButton(
                      onPressed: _busy ? null : () => _act('no_show'),
                      child: const Text('Client absent'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
