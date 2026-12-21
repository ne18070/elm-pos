import 'package:flutter/material.dart';

import '../models/order_problem.dart';
import '../utils/format.dart';
import 'form_feedback.dart';

const _offline = 'Envoi impossible. Vérifiez votre connexion et réessayez.';

/// « J'ai un problème avec cette commande » (migration 251), ou l'état du problème déjà
/// signalé. Rien si le serveur n'autorise aucun motif pour cette commande.
class OrderProblemSection extends StatelessWidget {
  const OrderProblemSection({
    super.key,
    required this.state,
    required this.businessName,
    required this.onReport,
    required this.onConfirm,
  });

  final OrderProblemState state;
  final String businessName;

  /// Lèvent [OrderProblemException] pour un refus lisible
  final Future<void> Function(OrderProblemReason reason, String? details) onReport;
  final Future<void> Function(bool solved, String? comment) onConfirm;

  @override
  Widget build(BuildContext context) {
    final problem = state.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem != null)
          _ProblemCard(problem: problem, businessName: businessName, onConfirm: onConfirm),
        if (state.canReport) ...[
          if (problem != null) const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) =>
                  OrderProblemSheet(reasons: state.reasons, businessName: businessName, onSubmit: onReport),
            ),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            icon: const Icon(Icons.report_problem_outlined, size: 20),
            label: const Text('J’ai un problème avec cette commande'),
          ),
        ],
      ],
    );
  }
}

/// Où en est le problème, et ce que le client peut faire
class _ProblemCard extends StatefulWidget {
  const _ProblemCard({required this.problem, required this.businessName, required this.onConfirm});

  final OrderProblem problem;
  final String businessName;
  final Future<void> Function(bool solved, String? comment) onConfirm;

  @override
  State<_ProblemCard> createState() => _ProblemCardState();
}

class _ProblemCardState extends State<_ProblemCard> {
  bool _busy = false;

  Future<void> _solved() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    try {
      await widget.onConfirm(true, null);
      say('Merci, le problème est clos.');
    } on OrderProblemException catch (e) {
      say(e.message);
    } catch (_) {
      say(_offline);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _dispute() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _DisputeSheet(onSubmit: (comment) => widget.onConfirm(false, comment)),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = widget.problem;
    final (title, text) = orderProblemClientText(p, widget.businessName);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  p.status == OrderProblemStatus.solved ? Icons.check_circle_outline : Icons.report_problem_outlined,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
              ],
            ),
            if (p.reason != null) ...[
              const SizedBox(height: 4),
              Text(
                'Problème signalé : ${p.reason!.shopLabel}',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (text.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(text, style: theme.textTheme.bodyMedium),
            ],
            if (p.status == OrderProblemStatus.answered && p.shopMessage != null) ...[
              const SizedBox(height: 8),
              Text('« ${p.shopMessage} »', style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
            ],
            if (p.status == OrderProblemStatus.answered) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : _solved,
                child: const Text('C’est réglé'),
              ),
              if (p.canDispute)
                TextButton(onPressed: _busy ? null : _dispute, child: const Text('Toujours pas réglé')),
            ] else if (p.status == OrderProblemStatus.open)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _busy ? null : _solved,
                  child: const Text('C’est réglé entre-temps'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Titre et explication montrés au client
(String, String) orderProblemClientText(OrderProblem p, String businessName) => switch (p.status) {
      OrderProblemStatus.open when p.withElm => (
          'L’équipe ELM suit votre problème',
          '$businessName doit aussi vous répondre. Gardez votre téléphone joignable : nous pouvons vous appeler.',
        ),
      OrderProblemStatus.open => (
          'Problème envoyé à la boutique',
          '$businessName a jusqu’au ${p.replyBy == null ? 'lendemain' : formatDateTime(p.replyBy!)} pour répondre. '
              'Sans réponse, l’équipe ELM prend le relais.',
        ),
      OrderProblemStatus.answered => (p.answer?.clientLabel ?? 'La boutique a répondu', ''),
      OrderProblemStatus.solved => ('Problème réglé', ''),
      OrderProblemStatus.closed => ('Réponse de l’équipe ELM', p.elmMessage ?? ''),
    };

/// Choix du motif + précision
class OrderProblemSheet extends StatefulWidget {
  const OrderProblemSheet({super.key, required this.reasons, required this.businessName, required this.onSubmit});

  final List<OrderProblemReason> reasons;
  final String businessName;
  final Future<void> Function(OrderProblemReason reason, String? details) onSubmit;

  @override
  State<OrderProblemSheet> createState() => _OrderProblemSheetState();
}

class _OrderProblemSheetState extends State<OrderProblemSheet> {
  final _details = TextEditingController();

  /// Un seul motif possible : déjà choisi
  late OrderProblemReason? _reason = widget.reasons.length == 1 ? widget.reasons.single : null;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final details = _details.text.trim();
    try {
      await widget.onSubmit(reason, details.isEmpty ? null : details);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = e is OrderProblemException ? e.message : _offline;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _SheetBody(
      title: 'Quel est le problème ?',
      intro: _reason == OrderProblemReason.notReceived
          ? '${widget.businessName} et l’équipe ELM sont prévenues tout de suite.'
          : '${widget.businessName} doit vous répondre sous 24 h. Sinon, l’équipe ELM prend le relais.',
      error: _error,
      children: [
        for (final reason in widget.reasons)
          ListTile(
            contentPadding: EdgeInsets.zero,
            selected: _reason == reason,
            leading: Icon(_reason == reason ? Icons.radio_button_checked : Icons.radio_button_off),
            title: Text(reason.label),
            onTap: _sending ? null : () => setState(() => _reason = reason),
          ),
        const SizedBox(height: 8),
        TextField(
          controller: _details,
          enabled: !_sending,
          maxLength: 500,
          minLines: 2,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Précisions (facultatif)',
            hintText: 'Ex : l’écran est cassé, il manque un article…',
          ),
        ),
        const SizedBox(height: 8),
        _SendButton(label: 'Envoyer', sending: _sending, onPressed: _reason == null ? null : _send),
        const SizedBox(height: 8),
        Text(
          'La boutique et ELM lisent ce message. Il n’est pas public.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// « Toujours pas réglé » : ce qui ne va pas, puis ELM prend le relais
class _DisputeSheet extends StatefulWidget {
  const _DisputeSheet({required this.onSubmit});

  final Future<void> Function(String? comment) onSubmit;

  @override
  State<_DisputeSheet> createState() => _DisputeSheetState();
}

class _DisputeSheetState extends State<_DisputeSheet> {
  final _comment = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    final comment = _comment.text.trim();
    try {
      await widget.onSubmit(comment.isEmpty ? null : comment);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = e is OrderProblemException ? e.message : _offline;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SheetBody(
      title: 'Toujours pas réglé ?',
      intro: 'L’équipe ELM va suivre votre problème avec la boutique.',
      error: _error,
      children: [
        TextField(
          controller: _comment,
          enabled: !_sending,
          maxLength: 500,
          minLines: 2,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Qu’est-ce qui ne va pas ? (facultatif)'),
        ),
        const SizedBox(height: 8),
        _SendButton(label: 'Prévenir ELM', sending: _sending, onPressed: _send),
      ],
    );
  }
}

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.title, required this.intro, required this.children, this.error});

  final String title;
  final String intro;
  final List<Widget> children;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(intro, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            if (error != null) ...[FormNotice(error!), const SizedBox(height: 8)],
            ...children,
          ],
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  const _SendButton({required this.label, required this.sending, required this.onPressed});

  final String label;
  final bool sending;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: sending ? null : onPressed,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
        child: sending
            ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
            : Text(label),
      );
}
