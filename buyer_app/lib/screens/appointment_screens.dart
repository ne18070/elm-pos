import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../models/appointment.dart';
import '../models/boutique.dart';
import '../models/service.dart';
import '../partner/partner_session.dart';
import '../services/analytics.dart';
import '../services/crash_reporting.dart';
import '../services/push_service.dart';
import '../widgets/form_feedback.dart';
import '../widgets/common.dart';
import '../utils/format.dart';
import '../utils/server_message.dart';
import '../widgets/phone_field.dart';
import '../widgets/open_external.dart';

/// Demande de rendez-vous : prestation (facultative), jour, créneau souhaité, coordonnées.
/// La boutique confirme, propose une autre heure ou refuse ; le client est prévenu.
class AppointmentRequestScreen extends StatefulWidget {
  const AppointmentRequestScreen({
    super.key,
    required this.info,
    required this.catalog,
    required this.repository,
    required this.store,
    this.initialService,
  });

  final BoutiqueInfo info;
  final List<ServiceItem> catalog;
  final BoutiqueRepository repository;
  final LocalStore store;
  final ServiceItem? initialService;

  @override
  State<AppointmentRequestScreen> createState() => _AppointmentRequestScreenState();
}

class _AppointmentRequestScreenState extends State<AppointmentRequestScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _note = TextEditingController();
  late String? _serviceId = widget.initialService?.id;
  late DateTime _date = _firstDay;
  late AppointmentSlot _slot = _firstOpenSlot(_date);
  TimeOfDay _time = const TimeOfDay(hour: 10, minute: 0);
  bool _sending = false;
  String? _error;

  static DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// Aujourd'hui tant qu'un créneau y reste ouvert (jusqu'à 19 h), sinon demain
  static DateTime get _firstDay => firstAppointmentDay(DateTime.now());

  /// Créneaux de journée, sans « Heure précise »
  static final _daySlots = AppointmentSlot.values.where((s) => s != AppointmentSlot.exact).toList();

  bool _slotOpen(AppointmentSlot slot) => appointmentSlotOpen(slot, _date, DateTime.now());

  static AppointmentSlot _firstOpenSlot(DateTime day) =>
      _daySlots.firstWhere((s) => appointmentSlotOpen(s, day, DateTime.now()), orElse: () => _daySlots.first);

  /// Le moment choisi est-il encore possible ? (le formulaire a pu rester ouvert)
  bool get _choiceOpen => _slot == AppointmentSlot.exact
      ? appointmentTimeOpen(_date, _time.hour, _time.minute, DateTime.now())
      : _slotOpen(_slot);

  /// Nouveau jour : un créneau (ou une heure) déjà passé ce jour-là est remplacé
  /// par le premier créneau encore ouvert
  void _selectDay(DateTime day) {
    setState(() {
      _date = day;
      if (!_choiceOpen) _slot = _firstOpenSlot(day);
    });
  }

  @override
  void initState() {
    super.initState();
    widget.store.customerDetails().then((saved) {
      if (!mounted) return;
      // Numéro du compte client d'abord : vérifié, il lie la boutique (migration 202)
      final profile = ClientAccount.instance.profile;
      if (_name.text.isEmpty) _name.text = saved?.name ?? profile?.name ?? '';
      if (_phone.text.isEmpty) _phone.text = profile?.phone ?? saved?.phone ?? '';
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: _today,
      lastDate: _today.add(const Duration(days: 90)),
      helpText: 'Jour souhaité',
    );
    if (picked != null) _selectDay(picked);
  }

  Future<void> _pickTime() async {
    // Aujourd'hui : le cadran s'ouvre sur la première heure possible, pas sur 10 h
    final now = DateTime.now();
    final initial = appointmentTimeOpen(_date, _time.hour, _time.minute, now)
        ? _time
        : TimeOfDay.fromDateTime(earliestAppointmentTime(now));
    final picked = await showTimePicker(context: context, initialTime: initial, helpText: 'Heure souhaitée');
    if (picked != null && !appointmentTimeOpen(_date, picked.hour, picked.minute, DateTime.now())) {
      if (!mounted) return;
      final first = earliestAppointmentTime(DateTime.now());
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(
            'Cette heure est trop proche ou déjà passée : choisissez à partir de '
            '${TimeOfDay.fromDateTime(first).format(context)}, ou un autre jour.',
          ),
        ));
      return;
    }
    if (picked != null) {
      setState(() {
        _time = picked;
        _slot = AppointmentSlot.exact;
      });
    }
  }

  Future<void> _submit() async {
    // Double appui : verrouillé AVANT toute attente, sinon deux demandes partent
    if (_sending) return;
    if (!validateAndReveal(_formKey)) return;
    // Formulaire resté ouvert : le moment choisi a pu passer entre-temps
    if (!_choiceOpen) {
      _selectDay(_date.isBefore(_firstDay) ? _firstDay : _date);
      setState(() => _error = 'Ce moment est déjà passé. Vérifiez le jour et le créneau proposés, puis renvoyez.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    final Appointment appointment;
    try {
      // Une boutique ne prend pas rendez-vous chez elle-même (un livreur, si)
      if (await PartnerSession.isTeamMemberOf(widget.info.id)) {
        if (mounted) {
          setState(() {
            _error = ownShopMessage;
            _sending = false;
          });
        }
        return;
      }
      appointment = await widget.repository.requestAppointment(
        businessId: widget.info.id,
        clientName: _name.text,
        clientPhone: withCountryCode(_phone.text),
        date: _date,
        slot: _slot,
        time: '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}',
        serviceItemId: _serviceId,
        note: _note.text,
      );
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _error = withoutOwnShopCode(e.message);
          _sending = false;
        });
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'La demande n’a pas pu être envoyée. Vérifiez votre connexion.';
          _sending = false;
        });
      }
      return;
    }

    Analytics.appointmentRequested();
    // La demande EXISTE désormais chez l'établissement : une erreur locale ci-dessous
    // n'est jamais présentée comme un échec d'envoi (le client la renverrait).
    try {
      await widget.store.saveAppointment(appointment);
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Rendez-vous non enregistré sur le téléphone');
    }
    try {
      final saved = await widget.store.customerDetails();
      await widget.store.saveCustomerDetails(
        CustomerDetails(
          name: _name.text.trim(),
          phone: withCountryCode(_phone.text),
          phone2: saved?.phone2,
          address: saved?.address,
          location: saved?.location,
        ),
      );
    } catch (error, stack) {
      CrashReporting.record(error, stack, reason: 'Coordonnées non enregistrées');
    }
    // Prévenu de la réponse : permission demandée ici, au moment où elle a du sens
    unawaited(PushService.instance.subscribeAppointment(appointment.token).then((_) {}, onError: (Object _) {}));
    // Numéro vérifié du compte : la boutique est liée dès cette demande
    unawaited(ClientAccount.instance.linkAfterRequest(LinkSource.appointment, appointment.token));
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => AppointmentDetailScreen(
          appointment: appointment,
          repository: widget.repository,
          store: widget.store,
          justRequested: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Prendre rendez-vous')),
      body: Form(
        key: _formKey,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  BoutiqueLogo(url: widget.info.logoUrl, size: 44),
                  const SizedBox(width: 12),
                  Expanded(child: Text(widget.info.name, style: theme.textTheme.titleMedium)),
                ],
              ),
              const SizedBox(height: 20),
              if (widget.catalog.isNotEmpty) ...[
                DropdownButtonFormField<String?>(
                  initialValue: _serviceId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Prestation'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Je ne sais pas encore')),
                    for (final s in widget.catalog)
                      DropdownMenuItem(value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() => _serviceId = v),
                ),
                const SizedBox(height: 16),
              ],
              Text('Jour souhaité', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SizedBox(
                height: 72,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (var i = 0; i < 14; i++)
                      Builder(builder: (context) {
                        final day = _firstDay.add(Duration(days: i));
                        final selected = DateUtils.isSameDay(day, _date);
                        const short = ['lun', 'mar', 'mer', 'jeu', 'ven', 'sam', 'dim'];
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            showCheckmark: false,
                            selected: selected,
                            onSelected: (_) => _selectDay(day),
                            label: SizedBox(
                              width: 40,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    DateUtils.isSameDay(day, _today) ? 'auj.' : short[day.weekday - 1],
                                    style: theme.textTheme.labelSmall,
                                  ),
                                  Text('${day.day}', style: theme.textTheme.titleMedium),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ActionChip(
                      avatar: const Icon(Icons.calendar_month_outlined, size: 18),
                      label: const Text('Autre date'),
                      onPressed: _pickDate,
                    ),
                  ],
                ),
              ),
              Text(
                formatDayLong(_date),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              Text('Moment souhaité', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final slot in _daySlots)
                    ChoiceChip(
                      selected: _slot == slot,
                      // Aujourd'hui, un créneau (presque) terminé ne se choisit plus
                      onSelected: _slotOpen(slot) ? (_) => setState(() => _slot = slot) : null,
                      label: Text('${slot.label} · ${slot.hint}${_slotOpen(slot) ? '' : ' (passé)'}'),
                    ),
                  ChoiceChip(
                    selected: _slot == AppointmentSlot.exact,
                    onSelected: (_) => _pickTime(),
                    avatar: const Icon(Icons.schedule_rounded, size: 18),
                    label: Text(_slot == AppointmentSlot.exact ? 'À ${_time.format(context)}' : 'Heure précise'),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Votre nom'),
                validator: (v) => (v ?? '').trim().length < 2 ? 'Indiquez votre nom.' : null,
              ),
              const SizedBox(height: 14),
              PhoneField(
                controller: _phone,
                decoration: const InputDecoration(
                  labelText: 'Votre téléphone',
                  helperText: 'Pour que l’établissement puisse vous joindre',
                ),
                validator: (v) => (v ?? '').replaceAll(RegExp(r'[^0-9]'), '').length < 8
                    ? 'Numéro incomplet, ex. 77 123 45 67.'
                    : examplePhoneError(v),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _note,
                minLines: 2,
                maxLines: 4,
                maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Précisions (optionnel)',
                  hintText: 'Ex : véhicule, type de coupe, problème rencontré…',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
      ),
      // Refus au-dessus du bouton : en bas du formulaire, on ne le voyait pas
      bottomNavigationBar: SubmitBar(
        notice: _error,
        button: FilledButton(
          onPressed: _sending ? null : _submit,
          child: _sending
              ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
              : const Text('Envoyer la demande'),
        ),
      ),
    );
  }
}

/// Détail d'un rendez-vous : réponse de la boutique, accepter une proposition, annuler.
class AppointmentDetailScreen extends StatefulWidget {
  const AppointmentDetailScreen({
    super.key,
    required this.appointment,
    required this.repository,
    required this.store,
    this.justRequested = false,
  });

  final Appointment appointment;
  final BoutiqueRepository repository;
  final LocalStore store;
  final bool justRequested;

  @override
  State<AppointmentDetailScreen> createState() => _AppointmentDetailScreenState();
}

class _AppointmentDetailScreenState extends State<AppointmentDetailScreen> {
  late Appointment _a = widget.appointment;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (!widget.justRequested) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final fresh = await widget.repository.appointment(_a.token);
      if (fresh == null || !mounted) return;
      setState(() => _a = fresh);
      await widget.store.saveAppointment(fresh);
    } catch (_) {
      // Hors ligne : dernier état connu
    }
  }

  Future<void> _act(String action) async {
    if (action == 'cancel') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Annuler ce rendez-vous ?'),
          content: Text('${_a.businessName} sera prévenu que vous ne viendrez pas.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Garder')),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Annuler le rendez-vous')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      final fresh = await widget.repository.respondAppointment(
        _a.token,
        action,
        expectedScheduledAt: action == 'accept' ? _a.scheduledAt : null,
      );
      await widget.store.saveAppointment(fresh);
      if (!mounted) return;
      setState(() => _a = fresh);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(action == 'accept' ? 'Rendez-vous confirmé' : 'Rendez-vous annulé')),
      );
    } on PostgrestException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(clientServerMessage(e, fallback: 'Action refusée. Actualisez le rendez-vous et réessayez.')),
        ));
      }
      // Ex. proposition changée entre-temps : afficher l'état réel
      unawaited(_refresh());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Action impossible. Vérifiez votre connexion.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final a = _a;
    final expired = a.isExpired(DateTime.now());
    final (IconData icon, Color bg, Color fg, String title, String hint) = switch (a.status) {
      'requested' || 'proposed' when expired => (
          Icons.event_busy_outlined,
          scheme.surfaceContainerHighest,
          scheme.onSurface,
          'Sans réponse',
          a.status == 'proposed'
              ? 'L’horaire proposé est passé. Faites une nouvelle demande, ou appelez l’établissement.'
              : '${a.businessName} n’a pas répondu à temps. Faites une nouvelle demande, ou appelez l’établissement.',
        ),
      'requested' => (
          Icons.hourglass_top_rounded,
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
          widget.justRequested ? 'Demande envoyée' : 'En attente de réponse',
          '${a.businessName} va confirmer l’horaire. Vous serez prévenu ici.',
        ),
      'confirmed' => (
          Icons.event_available_rounded,
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
          'Rendez-vous confirmé',
          a.scheduledAt == null ? '' : formatWhenLong(a.scheduledAt!),
        ),
      'proposed' => (
          Icons.schedule_rounded,
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
          'Autre horaire proposé',
          a.scheduledAt == null ? '' : '${formatWhenLong(a.scheduledAt!)} — cela vous convient ?',
        ),
      'declined' => (
          Icons.event_busy_rounded,
          scheme.errorContainer,
          scheme.onErrorContainer,
          'Non disponible',
          'Essayez un autre jour, ou contactez l’établissement.',
        ),
      'cancelled' => (Icons.cancel_outlined, scheme.surfaceContainerHighest, scheme.onSurface, 'Annulé', ''),
      'done' => (Icons.check_circle_outline_rounded, scheme.secondaryContainer, scheme.onSecondaryContainer, 'Effectué', 'Merci de votre visite !'),
      _ => (Icons.event_busy_outlined, scheme.surfaceContainerHighest, scheme.onSurface, a.statusLabel, ''),
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Mon rendez-vous')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Row(
              children: [
                BoutiqueLogo(url: a.logoUrl, size: 48),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.businessName, style: theme.textTheme.titleMedium),
                      if ((a.serviceName ?? '').isNotEmpty) Text(a.serviceName!, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: fg, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w700)),
                        if (hint.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(hint, style: theme.textTheme.bodyMedium?.copyWith(color: fg)),
                        ],
                        if ((a.shopMessage ?? '').isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text('« ${a.shopMessage} »', style: theme.textTheme.bodyMedium?.copyWith(color: fg, fontStyle: FontStyle.italic)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const SectionTitle('Votre demande'),
            Text('${formatDayLong(a.requestedDate)}, ${a.requestedSlotLabel}', style: theme.textTheme.bodyLarge),
            if ((a.clientNote ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(a.clientNote!, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            ],
            if ((a.businessPhone ?? '').isNotEmpty) ...[
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: () => openExternal(context, Uri(scheme: 'tel', path: a.businessPhone!.replaceAll(' ', ''))),
                icon: const Icon(Icons.call_outlined, size: 18),
                label: const Text('Appeler l’établissement'),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: a.needsClientAnswer || a.canCancel
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    if (a.canCancel)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _busy ? null : () => _act('cancel'),
                          child: const Text('Annuler'),
                        ),
                      ),
                    if (a.needsClientAnswer) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          onPressed: _busy ? null : () => _act('accept'),
                          child: const Text('Accepter cet horaire'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            )
          : null,
    );
  }
}
