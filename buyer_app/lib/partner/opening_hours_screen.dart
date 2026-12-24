import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/opening_hours.dart';
import '../widgets/form_feedback.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// Horaires proposés la première fois : la boutique n'a qu'à corriger
OpeningHours suggestedHours({required bool restaurant}) => OpeningHours({
      for (var day = 1; day <= (restaurant ? 7 : 6); day++)
        day: [restaurant ? const OpeningRange(11 * 60, 23 * 60) : const OpeningRange(9 * 60, 19 * 60)],
    });

/// Horaires de la semaine. Pop un [OpeningHoursResult] une fois enregistrés.
class OpeningHoursScreen extends StatefulWidget {
  const OpeningHoursScreen({super.key, required this.repository, required this.business, this.initial});

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// null : pas encore indiqués
  final OpeningHours? initial;

  @override
  State<OpeningHoursScreen> createState() => _OpeningHoursScreenState();
}

class OpeningHoursResult {
  const OpeningHoursResult(this.hours);

  /// null : horaires retirés
  final OpeningHours? hours;
}

class _OpeningHoursScreenState extends State<OpeningHoursScreen> {
  static const _maxRanges = 3;

  late final Map<int, List<OpeningRange>> _days = {
    for (final e in (widget.initial ?? suggestedHours(restaurant: widget.business.isRestaurant)).days.entries)
      e.key: [...e.value],
  };
  late final String _opened = _snapshot();
  bool _saving = false;
  String? _error;

  OpeningHours get _hours => OpeningHours({
        for (var day = 1; day <= 7; day++)
          if ((_days[day] ?? const []).isNotEmpty) day: _days[day]!,
      });

  String _snapshot() => jsonEncode(_hours.toJson());

  @override
  void initState() {
    super.initState();
    _opened; // valeurs d'ouverture, avant toute modification
  }

  void _change(VoidCallback change) => setState(() {
        change();
        _error = null;
      });

  void _toggle(int day, bool open) => _change(() {
        if (!open) {
          _days.remove(day);
          return;
        }
        // Mêmes horaires qu'un autre jour ouvert : le plus souvent, rien à corriger
        final other = _days.values.where((r) => r.isNotEmpty).firstOrNull;
        _days[day] = [...?other];
        if (other == null) _days[day] = [const OpeningRange(9 * 60, 19 * 60)];
      });

  Future<void> _pick(int day, int index, {required bool start}) async {
    final range = _days[day]![index];
    final current = start ? range.from : range.to;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
      helpText: '${openingDayNames[day - 1]} : ${start ? 'ouverture' : 'fermeture'}',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    final minutes = picked.hour * 60 + picked.minute;
    _change(() => _days[day]![index] =
        start ? OpeningRange(minutes, range.to) : OpeningRange(range.from, minutes));
  }

  /// Pause dans la journée : la dernière plage est coupée en deux
  void _addBreak(int day) => _change(() {
        final ranges = _days[day]!;
        final parts = ranges.last.split();
        if (parts != null) _days[day] = [...ranges.take(ranges.length - 1), ...parts];
      });

  void _copyToAll(int day) {
    _change(() {
      final ranges = _days[day]!;
      for (final other in _days.keys.toList()) {
        if (other != day) _days[other] = [...ranges];
      }
    });
    showPartnerToast(context, 'Mêmes horaires pour tous les jours ouverts');
  }

  Future<void> _save({bool remove = false}) async {
    final hours = remove ? null : _hours;
    final problem = hours == null
        ? null
        : hours.days.isEmpty
            ? 'Indiquez au moins un jour d’ouverture, ou retirez vos horaires.'
            : hours.overlapError;
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.setOpeningHours(widget.business.id, hours);
      if (mounted) Navigator.of(context).pop(OpeningHoursResult(hours));
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return UnsavedChangesScope(
      isDirty: () => _snapshot() != _opened,
      child: Scaffold(
        appBar: AppBar(title: const Text('Horaires d’ouverture')),
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.business.isRestaurant
                    ? 'Vos clients voient si vous êtes ouvert. En dehors de ces horaires, ils ne peuvent pas '
                        'commander en ligne.'
                    : 'Vos clients voient si vous êtes ouvert. En dehors de ces horaires, ils peuvent toujours '
                        'commander : l’appli leur dit que vous vous en occupez à l’ouverture.',
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              for (var day = 1; day <= 7; day++) ...[
                _DayRow(
                  day: day,
                  ranges: _days[day] ?? const [],
                  onToggle: _saving ? null : (open) => _toggle(day, open),
                  onPick: (index, start) => _pick(day, index, start: start),
                  onRemove: (index) => _change(() => _days[day]!.removeAt(index)),
                  onAddBreak: (_days[day]?.length ?? 0) < _maxRanges && _days[day]?.last.split() != null
                      ? () => _addBreak(day)
                      : null,
                  onCopy: _days.length > 1 ? () => _copyToAll(day) : null,
                ),
                const Divider(height: 1),
              ],
              if (widget.initial != null) ...[
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _saving ? null : () => _save(remove: true),
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  child: const Text('Ne plus afficher d’horaires'),
                ),
              ],
            ],
          ),
        ),
        bottomNavigationBar: SubmitBar(
          notice: _error,
          button: FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                : const Text('Enregistrer'),
          ),
        ),
      ),
    );
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({
    required this.day,
    required this.ranges,
    required this.onToggle,
    required this.onPick,
    required this.onRemove,
    required this.onAddBreak,
    required this.onCopy,
  });

  final int day;
  final List<OpeningRange> ranges;
  final ValueChanged<bool>? onToggle;
  final void Function(int index, bool start) onPick;
  final ValueChanged<int> onRemove;
  final VoidCallback? onAddBreak;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = openingDayNames[day - 1];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: ranges.isNotEmpty,
          onChanged: onToggle,
          title: Text(name, style: theme.textTheme.titleSmall),
          subtitle: ranges.isEmpty ? const Text('Fermé') : null,
        ),
        for (final (index, range) in ranges.indexed)
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: () => onPick(index, true),
                      child: Text(hourLabel(range.from), semanticsLabel: '$name, ouvre à ${hourLabel(range.from)}'),
                    ),
                    const Text('à'),
                    OutlinedButton(
                      onPressed: () => onPick(index, false),
                      child: Text(hourLabel(range.to), semanticsLabel: '$name, ferme à ${hourLabel(range.to)}'),
                    ),
                    if (range.allDay || range.endsNextDay)
                      Text(range.allDay ? '24 h/24' : 'le lendemain', style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              if (ranges.length > 1)
                IconButton(
                  tooltip: 'Retirer cette plage',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => onRemove(index),
                ),
            ],
          ),
        if (ranges.isNotEmpty)
          Wrap(
            children: [
              if (onAddBreak != null) TextButton(onPressed: onAddBreak, child: const Text('Ajouter une coupure')),
              if (onCopy != null) TextButton(onPressed: onCopy, child: const Text('Copier sur les autres jours')),
            ],
          ),
      ],
    );
  }
}
