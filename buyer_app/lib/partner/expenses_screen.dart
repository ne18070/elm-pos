import 'package:flutter/material.dart';

import '../services/analytics.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'dashboard_screen.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

// ─── Données ──────────────────────────────────────────────────────────────────

/// Types de dépense : mêmes ids que _expense_category (migration 236) et
/// EXPENSE_TYPES de la page web /depenses. Les comptes sont choisis par le serveur.
const expenseCategories = <(String, String)>[
  ('loyer', 'Loyer'),
  ('salaire', 'Salaires'),
  ('cs', 'Charges sociales'),
  ('transport', 'Transport'),
  ('telephone', 'Téléphone / Internet'),
  ('publicite', 'Publicité'),
  ('frais_banque', 'Frais bancaires'),
  ('impots', 'Impôts / Taxes'),
  ('fournitures', 'Fournitures'),
  ('eau_electricite', 'Eau / Électricité'),
  ('entretien', 'Entretien / Réparation'),
  ('autre', 'Autre dépense'),
];

/// Mode de paiement d'une dépense (record_expense : cash | mobile | card)
String expenseMethodLabel(String method) => switch (method) {
      'mobile' => 'Mobile money',
      'card' => 'Banque / carte',
      _ => 'Espèces',
    };

class Expense {
  const Expense({
    required this.id,
    required this.date,
    required this.description,
    required this.amount,
    required this.accountName,
    required this.method,
    this.createdByName,
  });

  factory Expense.fromJson(Map<String, dynamic> json) => Expense(
        id: '${json['id']}',
        date: DateTime.tryParse('${json['date']}') ?? DateTime.now(),
        description: '${json['description'] ?? ''}',
        amount: double.tryParse('${json['amount'] ?? 0}') ?? 0,
        accountName: '${json['account_name'] ?? ''}',
        method: '${json['method'] ?? 'cash'}',
        createdByName: json['created_by_name'] as String?,
      );

  final String id;
  final DateTime date;
  final String description;
  final double amount;
  final String accountName;
  final String method;
  final String? createdByName;
}

/// Réponse de list_expenses (migration 236)
class ExpenseList {
  const ExpenseList({required this.total, required this.byAccount, required this.items, required this.canDelete});

  factory ExpenseList.fromJson(Map<String, dynamic> json) => ExpenseList(
        total: double.tryParse('${json['total'] ?? 0}') ?? 0,
        byAccount: ((json['by_account'] as List?) ?? const [])
            .whereType<Map>()
            .map((a) => (name: '${a['account_name'] ?? ''}', amount: double.tryParse('${a['amount'] ?? 0}') ?? 0))
            .toList(),
        items: ((json['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Expense.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        canDelete: json['can_delete'] == true,
      );

  final double total;
  final List<({String name, double amount})> byAccount;
  final List<Expense> items;
  final bool canDelete;
}

// ─── Écran ────────────────────────────────────────────────────────────────────

/// Suivi des dépenses (loyer, salaires, transport…) : total, répartition, liste, ajout
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, required this.repository, required this.business, required this.access});

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Droits de ce compte sur [business] (bouton « Nouvelle dépense »)
  final GestionAccess access;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  static final _choices = [StatsPeriod.thisWeek(), StatsPeriod.thisMonth(), StatsPeriod.lastMonth()];

  StatsPeriod _period = StatsPeriod.thisMonth();
  ExpenseList? _data;
  String? _error;
  int _request = 0;

  GestionAccess get _access => widget.access;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final data = await widget.repository.expenses(widget.business.id, _period);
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

  Future<void> _add() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ExpenseForm(repository: widget.repository, business: widget.business),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Dépense enregistrée')));
      await _load();
    }
  }

  Future<void> _delete(Expense expense) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Supprimer cette dépense ?'),
        content: Text('${expense.description} · ${formatCurrency(expense.amount, widget.business.currency)}\n'
            'Elle sera aussi retirée de la comptabilité.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.repository.deleteExpense(expense.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Dépense supprimée')));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(partnerErrorMessage(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    Analytics.screenOf(context, AnalyticsScreen.gestionExpenses);
    final data = _data;
    final currency = widget.business.currency;
    final theme = Theme.of(context);
    String money(double v) => formatCurrency(v, currency);

    return Scaffold(
      appBar: AppBar(title: const Text('Dépenses')),
      floatingActionButton: _access.recordExpense
          ? FloatingActionButton.extended(
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: const Text('Nouvelle dépense'),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          children: [
            PeriodChips(selected: _period, onSelected: _select, choices: _choices),
            const SizedBox(height: 16),
            if (data == null && _error != null)
              Padding(
                padding: const EdgeInsets.only(top: 60),
                child: Column(children: [
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _load, child: const Text('Réessayer')),
                ]),
              )
            else if (data == null)
              const ListSkeleton(inline: true, padding: EdgeInsets.only(top: 8))
            else ...[
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Total des dépenses', style: theme.textTheme.labelLarge),
                      const SizedBox(height: 4),
                      Text(money(data.total),
                          style: theme.textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w800, color: theme.colorScheme.error)),
                      for (final a in data.byAccount) ...[
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(child: Text(a.name, overflow: TextOverflow.ellipsis)),
                          Text(money(a.amount), style: const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                        const SizedBox(height: 4),
                        LinearProgressIndicator(
                          value: data.total <= 0 ? 0 : a.amount / data.total,
                          minHeight: 6,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (data.items.isEmpty)
                PartnerEmptyState(
                  icon: Icons.receipt_long_outlined,
                  message: _access.recordExpense
                      ? 'Aucune dépense sur cette période.\nNotez ici le loyer, les salaires, le transport… '
                          'pour savoir ce qu’il vous reste vraiment.'
                      : 'Aucune dépense sur cette période.',
                )
              else
                for (final e in data.items)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(e.description),
                      subtitle: Text([
                        '${e.date.day.toString().padLeft(2, '0')}/${e.date.month.toString().padLeft(2, '0')}/${e.date.year}',
                        e.accountName,
                        expenseMethodLabel(e.method),
                        if (e.createdByName != null) 'par ${e.createdByName}',
                      ].join(' · ')),
                      trailing: Text(money(e.amount), style: const TextStyle(fontWeight: FontWeight.w700)),
                      onLongPress: data.canDelete ? () => _delete(e) : null,
                    ),
                  ),
              if (data.items.isNotEmpty && data.canDelete)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Appui long sur une dépense pour la supprimer.',
                      style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Qui voit et enregistre les dépenses dans le menu — le serveur décide (droits
/// personnalisés compris) ; ceci évite de montrer ce qui serait refusé
/// Droits « Gestion » d'un établissement : ceux que le serveur vérifie
/// (my_gestion_access, migration 239 — droits accordés ou retirés compris).
/// [GestionAccess.fromRole] : la règle par défaut des rôles, seulement quand le
/// serveur n'a pas répondu (hors ligne, migration absente).
class GestionAccess {
  const GestionAccess({
    required this.dashboard,
    required this.viewExpenses,
    required this.recordExpense,
    required this.deleteExpense,
  });

  factory GestionAccess.fromJson(Map<String, dynamic> json) => GestionAccess(
        dashboard: json['dashboard'] == true,
        viewExpenses: json['view_expenses'] == true,
        recordExpense: json['record_expense'] == true,
        deleteExpense: json['delete_expense'] == true,
      );

  /// Rôles par défaut de renderer/lib/permissions.ts, sans les droits personnalisés
  factory GestionAccess.fromRole(PartnerBusiness business) {
    final role = business.role;
    final manager = const {'owner', 'admin', 'manager'}.contains(role);
    bool has(String f) => business.features.contains(f) || business.types.contains(f);
    return GestionAccess(
      dashboard: manager,
      viewExpenses: manager && (has('expenses') || has('comptabilite')),
      recordExpense: manager && has('expenses'),
      deleteExpense: const {'owner', 'admin'}.contains(role) && has('expenses'),
    );
  }

  static const none = GestionAccess(dashboard: false, viewExpenses: false, recordExpense: false, deleteExpense: false);

  /// Tableau de bord (view_analytics)
  final bool dashboard;

  /// Suivi des dépenses (view_depenses : module Dépenses ou Comptabilité)
  final bool viewExpenses;

  /// Nouvelle dépense (manage_expenses : module Dépenses)
  final bool recordExpense;

  /// Suppression (delete_expense) — la liste la confirme aussi (list_expenses.can_delete)
  final bool deleteExpense;

  /// Au moins une entrée du menu Gestion
  bool get any => dashboard || viewExpenses;
}

// ─── Formulaire ───────────────────────────────────────────────────────────────

class ExpenseForm extends StatefulWidget {
  const ExpenseForm({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<ExpenseForm> createState() => _ExpenseFormState();
}

class _ExpenseFormState extends State<ExpenseForm> {
  final _amount = TextEditingController();
  final _description = TextEditingController();
  String _category = expenseCategories.first.$1;
  String _method = 'cash';
  DateTime _date = DateTime.now();
  bool _saving = false;
  String? _amountError;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 2),
      lastDate: now,
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    final amount = parseAmount(_amount.text);
    if (amount == null || amount <= 0) {
      setState(() => _amountError = 'Indiquez le montant payé');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.recordExpense(
        businessId: widget.business.id,
        category: _category,
        amount: amount,
        date: _date,
        description: _description.text.trim(),
        method: _method,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = partnerErrorMessage(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = DateUtils.isSameDay(_date, DateTime.now());
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Nouvelle dépense', style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(labelText: 'Type de dépense'),
              items: [
                for (final (id, label) in expenseCategories) DropdownMenuItem(value: id, child: Text(label)),
              ],
              onChanged: (v) => setState(() => _category = v ?? _category),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Montant',
                suffixText: currencyLabel(widget.business.currency),
                errorText: _amountError,
              ),
              onChanged: (_) {
                if (_amountError != null) setState(() => _amountError = null);
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _description,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Détail (facultatif)',
                hintText: 'Ex : loyer de décembre',
              ),
            ),
            const SizedBox(height: 16),
            Text('Payé en', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'cash', label: Text('Espèces')),
                ButtonSegment(value: 'mobile', label: Text('Mobile money')),
                ButtonSegment(value: 'card', label: Text('Banque')),
              ],
              selected: {_method},
              showSelectedIcon: false,
              onSelectionChanged: (s) => setState(() => _method = s.first),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_outlined),
              title: Text(today
                  ? 'Aujourd’hui'
                  : '${_date.day.toString().padLeft(2, '0')}/${_date.month.toString().padLeft(2, '0')}/${_date.year}'),
              trailing: TextButton(onPressed: _pickDate, child: const Text('Changer')),
            ),
            if (_error != null) ...[
              const SizedBox(height: 4),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Enregistrer la dépense'),
            ),
          ],
        ),
      ),
    );
  }
}
