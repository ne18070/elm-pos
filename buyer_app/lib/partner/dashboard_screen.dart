import 'package:flutter/material.dart';

import '../services/analytics.dart';
import '../utils/format.dart';
import '../theme.dart';
import 'expenses_screen.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

// ─── Période ──────────────────────────────────────────────────────────────────

/// Période des chiffres : du [start] (inclus) au [end] (exclu), en jours
class StatsPeriod {
  const StatsPeriod(this.label, this.start, this.end, {this.compareWith});

  final String label;
  final DateTime start;
  final DateTime end;

  /// Période de comparaison ; null : même durée, juste avant (choix du serveur)
  final StatsPeriod? compareWith;

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static StatsPeriod today([DateTime? now]) {
    final d = _day(now ?? DateTime.now());
    return StatsPeriod('Aujourd’hui', d, d.add(const Duration(days: 1)));
  }

  /// Du lundi à aujourd'hui, comparé aux mêmes jours de la semaine dernière (comme le web)
  static StatsPeriod thisWeek([DateTime? now]) {
    final n = now ?? DateTime.now();
    final monday = n.day - (n.weekday - 1);
    return StatsPeriod(
      'Cette semaine',
      DateTime(n.year, n.month, monday),
      DateTime(n.year, n.month, n.day + 1),
      compareWith: StatsPeriod(
        'semaine dernière',
        DateTime(n.year, n.month, monday - 7),
        DateTime(n.year, n.month, n.day - 6),
      ),
    );
  }

  static StatsPeriod thisMonth([DateTime? now]) {
    final n = now ?? DateTime.now();
    return StatsPeriod('Ce mois', DateTime(n.year, n.month), DateTime(n.year, n.month + 1));
  }

  static StatsPeriod lastMonth([DateTime? now]) {
    final n = now ?? DateTime.now();
    return StatsPeriod('Mois dernier', DateTime(n.year, n.month - 1), DateTime(n.year, n.month));
  }

  static List<StatsPeriod> get choices => [today(), thisWeek(), thisMonth(), lastMonth()];

  /// « 2026-12-16 », comme les paramètres date des RPC
  static String iso(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Choix de la période (puces)
class PeriodChips extends StatelessWidget {
  const PeriodChips({super.key, required this.selected, required this.onSelected, this.choices});

  final StatsPeriod selected;
  final ValueChanged<StatsPeriod> onSelected;
  final List<StatsPeriod>? choices;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final p in choices ?? StatsPeriod.choices)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(p.label),
                  selected: p.label == selected.label,
                  onSelected: (_) => onSelected(p),
                ),
              ),
          ],
        ),
      );
}

// ─── Données ──────────────────────────────────────────────────────────────────

/// Réponse de partner_dashboard (migration 236)
class PartnerDashboard {
  const PartnerDashboard({
    required this.salesTotal,
    required this.salesCount,
    required this.previousSales,
    required this.toCollect,
    required this.daily,
    required this.topItems,
    this.expensesTotal,
    this.result,
    this.compareLabel = 'période précédente',
  });

  /// Autre période de comparaison que celle du serveur
  PartnerDashboard comparedTo(String label, double sales) => PartnerDashboard(
        salesTotal: salesTotal,
        salesCount: salesCount,
        previousSales: sales,
        toCollect: toCollect,
        daily: daily,
        topItems: topItems,
        expensesTotal: expensesTotal,
        result: result,
        compareLabel: label,
      );

  factory PartnerDashboard.fromJson(Map<String, dynamic> json) {
    double num(Object? v) => double.tryParse('${v ?? 0}') ?? 0;
    double? numOrNull(Object? v) => v == null ? null : double.tryParse('$v');
    return PartnerDashboard(
      salesTotal: num(json['sales_total']),
      salesCount: int.tryParse('${json['sales_count'] ?? 0}') ?? 0,
      previousSales: num(json['previous_sales']),
      toCollect: num(json['to_collect']),
      expensesTotal: numOrNull(json['expenses_total']),
      result: numOrNull(json['result']),
      daily: ((json['daily'] as List?) ?? const [])
          .whereType<Map>()
          .map((d) => (date: DateTime.tryParse('${d['date']}') ?? DateTime.now(), sales: num(d['sales'])))
          .toList(),
      topItems: ((json['top_items'] as List?) ?? const [])
          .whereType<Map>()
          .map((t) => (name: '${t['name'] ?? ''}', quantity: num(t['quantity']), revenue: num(t['revenue'])))
          .toList(),
    );
  }

  /// Ventes encaissées (commandes payées + travaux payés)
  final double salesTotal;
  final int salesCount;

  /// Ventes de la période de comparaison ([compareLabel])
  final double previousSales;
  final String compareLabel;

  /// Reste à encaisser sur les ventes de la période
  final double toCollect;

  /// null : pas le droit de voir les dépenses
  final double? expensesTotal;

  /// Ventes − dépenses ; null : pas le droit de voir le bénéfice
  final double? result;

  final List<({DateTime date, double sales})> daily;
  final List<({String name, double quantity, double revenue})> topItems;

  double get averageSale => salesCount == 0 ? 0 : salesTotal / salesCount;

  /// « +12 % » par rapport à la période d'avant ; null sans base de comparaison
  String? get trendLabel {
    if (previousSales <= 0) return null;
    final pct = ((salesTotal - previousSales) / previousSales * 100).round();
    return '${pct >= 0 ? '+' : '−'}${pct.abs()} % vs $compareLabel';
  }
}

// ─── Écran ────────────────────────────────────────────────────────────────────

/// Tableau de bord de la boutique : ventes, reste à encaisser, dépenses, meilleures ventes
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.repository, required this.business, required this.access});

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Droits de ce compte (Dépenses ouvertes depuis le tableau de bord)
  final GestionAccess access;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  StatsPeriod _period = StatsPeriod.today();
  PartnerDashboard? _data;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    final period = _period;
    try {
      final data = await widget.repository.dashboard(widget.business.id, period);
      if (!mounted || request != _request) return;
      setState(() {
        _data = data;
        _error = null;
      });
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = partnerErrorMessage(e));
    }
  }

  void _select(StatsPeriod period) {
    setState(() {
      _period = period;
      _data = null;
      _error = null;
    });
    _load();
  }

  Future<void> _openExpenses() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => ExpensesScreen(repository: widget.repository, business: widget.business, access: widget.access),
    ));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.gestionDashboard);
    final data = _data;
    final currency = widget.business.currency;
    final theme = Theme.of(context);
    String money(double v) => formatCurrency(v, currency);

    return Scaffold(
      appBar: AppBar(title: const Text('Tableau de bord')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            PeriodChips(selected: _period, onSelected: _select),
            const SizedBox(height: 16),
            if (data == null && _error != null)
              _Retry(message: _error!, onRetry: _load)
            else if (data == null)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              _BigFigure(
                label: 'Ventes encaissées',
                value: money(data.salesTotal),
                caption: [
                  '${data.salesCount} vente${data.salesCount > 1 ? 's' : ''}',
                  if (data.salesCount > 0) 'panier moyen ${money(data.averageSale)}',
                  if (data.trendLabel != null) data.trendLabel!,
                ].join(' · '),
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Figure(
                      label: 'Reste à encaisser',
                      value: money(data.toCollect),
                      color: data.toCollect > 0 ? theme.colorScheme.warning : null,
                    ),
                  ),
                  if (data.expensesTotal != null) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: _Figure(
                        label: 'Dépenses',
                        value: money(data.expensesTotal!),
                        color: theme.colorScheme.error,
                        onTap: _openExpenses,
                      ),
                    ),
                  ],
                ],
              ),
              if (data.result != null) ...[
                const SizedBox(height: 12),
                _Figure(
                  label: 'Ventes − dépenses',
                  value: money(data.result!),
                  color: data.result! < 0 ? theme.colorScheme.error : theme.colorScheme.success,
                  caption: 'Sans le coût d’achat des produits vendus',
                ),
              ],
              if (data.daily.length > 1) ...[
                const SizedBox(height: 24),
                Text('Ventes par jour', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                _DailyBars(daily: data.daily, currency: currency),
              ],
              const SizedBox(height: 24),
              Text('Meilleures ventes', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              if (data.topItems.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Aucune vente encaissée sur cette période.'),
                )
              else
                for (final (i, item) in data.topItems.indexed)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(radius: 14, child: Text('${i + 1}')),
                    title: Text(item.name),
                    subtitle: Text('Quantité : ${amountInput(item.quantity)}'),
                    trailing: Text(money(item.revenue), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
              if (data.expensesTotal != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _openExpenses,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: const Text('Suivi des dépenses'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _BigFigure extends StatelessWidget {
  const _BigFigure({required this.label, required this.value, required this.caption});

  final String label;
  final String value;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
            ),
            const SizedBox(height: 4),
            Text(caption, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value, this.color, this.caption, this.onTap});

  final String label;
  final String value;
  final Color? color;
  final String? caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(label, style: theme.textTheme.labelLarge)),
                  if (onTap != null) const Icon(Icons.chevron_right, size: 18),
                ],
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: color)),
              ),
              if (caption != null) ...[
                const SizedBox(height: 2),
                Text(caption!, style: theme.textTheme.bodySmall),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Barres des ventes par jour ; toucher une barre affiche le montant
class _DailyBars extends StatelessWidget {
  const _DailyBars({required this.daily, required this.currency});

  final List<({DateTime date, double sales})> daily;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final max = daily.fold<double>(0, (m, d) => d.sales > m ? d.sales : m);
    final showDays = daily.length <= 10;
    return SizedBox(
      height: 120,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in daily)
            Expanded(
              child: Tooltip(
                message: '${d.date.day}/${d.date.month} : ${formatCurrency(d.sales, currency)}',
                triggerMode: TooltipTriggerMode.tap,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      height: max <= 0 ? 2 : 2 + 88 * (d.sales / max),
                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 16,
                      child: showDays || d.date.day == 1 || d.date.day % 5 == 0
                          ? Text('${d.date.day}', style: theme.textTheme.labelSmall)
                          : null,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Retry extends StatelessWidget {
  const _Retry({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 60),
        child: Column(
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ),
      );
}
