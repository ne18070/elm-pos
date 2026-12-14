import 'package:flutter/material.dart';

import '../utils/format.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// Argent à remettre par les livreurs (migration 219) : espèces qu'ils ont encaissées,
/// dues à la boutique jusqu'à ce qu'elle confirme les avoir reçues.
class LivreurCashEntry {
  const LivreurCashEntry({
    required this.id,
    required this.kind,
    required this.amount,
    required this.createdAt,
    this.orderLabel,
    this.note,
    this.actorName,
    this.requalifiable = false,
  });

  factory LivreurCashEntry.fromJson(Map<String, dynamic> json) => LivreurCashEntry(
        id: int.tryParse('${json['id']}') ?? 0,
        kind: '${json['kind']}',
        amount: double.tryParse('${json['amount']}') ?? 0,
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
        orderLabel: json['order_label'] as String?,
        note: json['note'] as String?,
        actorName: json['actor_name'] as String?,
        requalifiable: json['requalifiable'] == true,
      );

  final int id;

  /// collected (encaissé) · remitted (reçu par la boutique) · corrected (retiré du compte) ·
  /// declared (déclaré hors espèces, pas dû)
  final String kind;
  final double amount;
  final DateTime createdAt;
  final String? orderLabel;
  final String? note;
  final String? actorName;

  /// Déclaré hors espèces : la boutique peut dire « c'était des espèces » (migration 220)
  final bool requalifiable;

  /// Effet sur ce que le livreur doit
  String get sign => switch (kind) { 'collected' => '+ ', 'declared' => '', _ => '− ' };

  /// Mêmes textes que le web (livreurCashLabel, renderer/components/livreurs/LivreurCashDrawer.tsx)
  String get label => switch (kind) {
        'collected' => 'Encaissé${orderLabel == null ? '' : ' · $orderLabel'}${note == null ? '' : ' · $note'}',
        'declared' => 'Déclaré : ${note?.toLowerCase() ?? 'autre paiement'}${orderLabel == null ? '' : ' · $orderLabel'}',
        'remitted' => 'Remis à la boutique${actorName == null ? '' : ' · reçu par $actorName'}',
        _ => 'Corrigé${note == null ? '' : ' · $note'}',
      };
}

class LivreurCash {
  const LivreurCash({
    required this.livreurId,
    required this.name,
    required this.balance,
    this.declared = 0,
    this.entries = const [],
  });

  factory LivreurCash.fromJson(Map<String, dynamic> json) => LivreurCash(
        livreurId: '${json['livreur_id']}',
        name: '${json['name'] ?? 'Livreur'}',
        balance: double.tryParse('${json['balance']}') ?? 0,
        declared: double.tryParse('${json['declared_7d']}') ?? 0,
        entries: ((json['entries'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => LivreurCashEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  final String livreurId;
  final String name;

  /// Reste à remettre
  final double balance;

  /// Déclaré hors espèces ces 7 derniers jours, à vérifier (liste de la boutique)
  final double declared;

  /// 60 derniers mouvements, le plus récent d'abord
  final List<LivreurCashEntry> entries;
}

/// Espace livreur : ce qu'il doit remettre, détail au toucher
class LivreurCashCard extends StatelessWidget {
  const LivreurCashCard({super.key, required this.cash, required this.currency, required this.onTap});

  final LivreurCash cash;
  final String currency;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Icons.payments_outlined),
          title: const Text('Espèces à remettre à la boutique'),
          subtitle: Text(
            formatCurrency(cash.balance, currency),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: onTap,
        ),
      );
}

/// Boutique : livreurs qui ont encaissé des espèces et ce qu'ils doivent remettre
class LivreursCashScreen extends StatefulWidget {
  const LivreursCashScreen({super.key, required this.repository, required this.business});

  final PartnerRepository repository;
  final PartnerBusiness business;

  @override
  State<LivreursCashScreen> createState() => _LivreursCashScreenState();
}

class _LivreursCashScreenState extends State<LivreursCashScreen> {
  List<LivreurCash>? _livreurs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final livreurs = await widget.repository.livreursCash(widget.business.id);
      if (mounted) {
        setState(() {
          _livreurs = livreurs;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    }
  }

  Future<void> _open(LivreurCash livreur) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => LivreurCashScreen(
        repository: widget.repository,
        business: widget.business,
        livreurId: livreur.livreurId,
      ),
    ));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final livreurs = _livreurs;
    final currency = widget.business.currency;
    return Scaffold(
      appBar: AppBar(title: const Text('Argent des livreurs')),
      body: livreurs == null
          ? _CashLoading(error: _error, onRetry: _load)
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  if (_error != null) Text(_error!),
                  if (livreurs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 60),
                      child: PartnerEmptyState(
                        icon: Icons.payments_outlined,
                        message: 'Aucune espèce encaissée par vos livreurs.\n'
                            'Quand un livreur encaisse une commande en espèces depuis son espace, '
                            'le montant qu’il doit vous remettre apparaît ici.',
                      ),
                    ),
                  for (final l in livreurs)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Text(l.name),
                        subtitle: Text([
                          l.balance > 0 ? 'À recevoir' : 'Rien à recevoir',
                          if (l.declared > 0)
                            '${formatCurrency(l.declared, currency)} déclarés hors espèces sur 7 jours, à vérifier',
                        ].join('\n')),
                        trailing: Text(
                          formatCurrency(l.balance, currency),
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        onTap: () => _open(l),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

/// Compte d'un livreur. [livreurId] : vu par la boutique, qui confirme l'argent reçu ;
/// null : le livreur voit le sien.
class LivreurCashScreen extends StatefulWidget {
  const LivreurCashScreen({super.key, required this.repository, required this.business, this.livreurId});

  final PartnerRepository repository;
  final PartnerBusiness business;
  final String? livreurId;

  @override
  State<LivreurCashScreen> createState() => _LivreurCashScreenState();
}

class _LivreurCashScreenState extends State<LivreurCashScreen> {
  LivreurCash? _cash;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final cash = await widget.repository.livreurCash(widget.business.id, livreurId: widget.livreurId);
      if (!mounted) return;
      setState(() {
        _cash = cash;
        _error = cash == null ? 'Compte livreur introuvable.' : null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    }
  }

  Future<void> _settle(LivreurCash cash) async {
    final result = await showDialog<({double amount, String? reason})>(
      context: context,
      builder: (_) => SettleLivreurCashDialog(cash: cash, currency: widget.business.currency),
    );
    if (result == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.repository.settleLivreurCash(cash, result.amount, result.reason);
      if (mounted) showPartnerToast(context, result.reason == null ? 'Argent reçu enregistré' : 'Correction enregistrée');
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    }
    // Relu même après un refus : le montant a pu changer entre-temps
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _requalify(LivreurCashEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('C’était des espèces ?'),
        content: Text('${formatCurrency(entry.amount, widget.business.currency)} seront ajoutés à ce que le livreur '
            'doit vous remettre, et le paiement de la commande corrigé.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Confirmer')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.repository.requalifyLivreurPayment(entry.id);
      if (mounted) showPartnerToast(context, 'Paiement corrigé : compté en espèces');
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    }
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cash = _cash;
    final currency = widget.business.currency;
    final forShop = widget.livreurId != null;
    return Scaffold(
      appBar: AppBar(title: Text(forShop ? (cash?.name ?? 'Livreur') : 'Argent à remettre')),
      bottomNavigationBar: forShop && cash != null && cash.balance > 0
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _settle(cash),
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('J’ai reçu l’argent'),
                ),
              ),
            )
          : null,
      body: cash == null
          ? _CashLoading(error: _error, onRetry: _load)
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  Text(forShop ? 'À recevoir' : 'À remettre à ${widget.business.name}', style: theme.textTheme.bodyMedium),
                  Text(
                    formatCurrency(cash.balance, currency),
                    style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    forShop
                        ? 'Espèces encaissées par le livreur depuis son espace.'
                        : 'Espèces que vous avez encaissées. La boutique confirme quand elle les reçoit.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const Divider(height: 28),
                  if (cash.entries.isEmpty) const Text('Aucun encaissement en espèces.'),
                  for (final e in cash.entries) ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(e.label),
                      subtitle: Text(formatDateTime(e.createdAt)),
                      trailing: Text('${e.sign}${formatCurrency(e.amount, currency)}'),
                    ),
                    if (forShop && e.requalifiable)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: _busy ? null : () => _requalify(e),
                          child: const Text('C’était des espèces'),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}

class _CashLoading extends StatelessWidget {
  const _CashLoading({required this.error, required this.onRetry});

  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: error == null
            ? const CircularProgressIndicator()
            : Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
                  ],
                ),
              ),
      );
}

/// Montant reçu (tout par défaut), ou correction motivée sans argent reçu
class SettleLivreurCashDialog extends StatefulWidget {
  const SettleLivreurCashDialog({super.key, required this.cash, required this.currency});

  final LivreurCash cash;
  final String currency;

  @override
  State<SettleLivreurCashDialog> createState() => _SettleLivreurCashDialogState();
}

class _SettleLivreurCashDialogState extends State<SettleLivreurCashDialog> {
  late final _amount = TextEditingController(text: amountInput(widget.cash.balance));
  final _reason = TextEditingController();
  bool _correction = false;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final balance = widget.cash.balance;
    final amount = parseAmount(_amount.text);
    final tooHigh = amount != null && amount > balance;
    final reason = _reason.text.trim();
    final valid = amount != null && amount > 0 && !tooHigh && (!_correction || reason.isNotEmpty);
    return AlertDialog(
      title: Text(_correction ? 'Corriger le compte' : 'Argent reçu'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _correction ? 'Montant à retirer du compte' : 'Montant reçu en espèces',
                suffixText: currencyLabel(widget.currency),
                errorText: tooHigh ? 'Au plus ${formatCurrency(balance, widget.currency)}' : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (amount != null && amount > 0 && amount < balance) ...[
              const SizedBox(height: 8),
              Text('Il restera ${formatCurrency(balance - amount, widget.currency)} à remettre.'),
            ],
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _correction,
              title: const Text('Pas d’argent reçu : erreur ou dépense'),
              onChanged: (v) => setState(() => _correction = v ?? false),
            ),
            if (_correction)
              TextField(
                controller: _reason,
                maxLength: 160,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Motif', hintText: 'Ex : payé par Wave, essence'),
                onChanged: (_) => setState(() {}),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Annuler')),
        FilledButton(
          onPressed:
              valid ? () => Navigator.of(context).pop((amount: amount, reason: _correction ? reason : null)) : null,
          child: const Text('Confirmer'),
        ),
      ],
    );
  }
}
