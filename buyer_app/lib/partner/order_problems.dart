import 'package:flutter/material.dart';

import '../models/order_problem.dart';
import '../utils/format.dart';
import '../widgets/form_feedback.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// En tête de « Commandes » : problèmes auxquels la boutique doit répondre (migration 251)
class OrderProblemsBanner extends StatelessWidget {
  const OrderProblemsBanner({super.key, required this.problems, required this.onOpen});

  /// Seulement ceux qui attendent la boutique
  final List<OrderProblem> problems;
  final ValueChanged<OrderProblem> onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onErrorContainer;
    final count = problems.length;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      color: theme.colorScheme.errorContainer,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              count == 1 ? 'Un client attend votre réponse' : '$count clients attendent votre réponse',
              style: theme.textTheme.titleSmall?.copyWith(color: color),
            ),
          ),
          for (final p in problems)
            ListTile(
              textColor: color,
              iconColor: color,
              title: Text(p.customerName ?? 'Client'),
              subtitle: Text(
                [p.reason?.shopLabel ?? 'Problème signalé', if (p.withElm) 'suivi par ELM'].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => onOpen(p),
            ),
        ],
      ),
    );
  }
}

/// Problème de la commande ouverte : ce que dit le client, la réponse, la décision d'ELM
class OrderProblemCard extends StatelessWidget {
  const OrderProblemCard({super.key, required this.problem, required this.onReply});

  final OrderProblem problem;
  final VoidCallback? onReply;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = problem;
    final color = p.awaitsShop ? scheme.onErrorContainer : scheme.onSurface;
    final body = theme.textTheme.bodyMedium?.copyWith(color: color);
    final (title, hint) = switch (p.status) {
      OrderProblemStatus.open => (
          'Le client signale un problème',
          p.withElm
              ? 'L’équipe ELM suit ce problème. Répondez au client dès maintenant.'
              : 'Répondez avant le ${p.replyBy == null ? 'délai de 24 h' : formatDateTime(p.replyBy!)}. '
                  'Ensuite, l’équipe ELM prend le relais.',
        ),
      OrderProblemStatus.answered => ('Vous avez répondu au client', 'Il doit confirmer que c’est réglé.'),
      OrderProblemStatus.solved => ('Problème réglé', 'Le client l’a confirmé.'),
      OrderProblemStatus.closed => ('Problème clos par ELM', p.elmMessage ?? ''),
    };
    return Card(
      margin: EdgeInsets.zero,
      color: p.awaitsShop ? scheme.errorContainer : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleSmall?.copyWith(color: color)),
            const SizedBox(height: 4),
            if (p.reason != null) Text(p.reason!.shopLabel, style: body?.copyWith(fontWeight: FontWeight.w600)),
            if (p.details != null) Text('« ${p.details} »', style: body),
            if (p.answer != null && p.status != OrderProblemStatus.solved) ...[
              const SizedBox(height: 6),
              Text(
                'Votre réponse : ${[p.answer!.label, if (p.shopMessage != null) p.shopMessage!].join('. ')}',
                style: body,
              ),
            ],
            if (p.awaitsShop && p.answer != null) ...[
              const SizedBox(height: 6),
              Text(
                'Le client répond que ce n’est pas réglé${p.clientReply == null ? '.' : ' : « ${p.clientReply} »'}',
                style: body,
              ),
            ],
            if (hint.isNotEmpty) ...[const SizedBox(height: 6), Text(hint, style: body)],
            if (p.awaitsShop) ...[
              const SizedBox(height: 10),
              FilledButton(onPressed: onReply, child: const Text('Répondre au client')),
            ],
          ],
        ),
      ),
    );
  }
}

/// Réponse au client. true : envoyée ; null : refermée.
Future<bool?> showOrderProblemReply(
  BuildContext context, {
  required PartnerRepository repository,
  required String orderId,
}) =>
    showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => OrderProblemReplySheet(
        onSubmit: (answer, message) => repository.replyOrderProblem(orderId, answer, message),
      ),
    );

class OrderProblemReplySheet extends StatefulWidget {
  const OrderProblemReplySheet({super.key, required this.onSubmit});

  final Future<void> Function(OrderProblemAnswer answer, String? message) onSubmit;

  @override
  State<OrderProblemReplySheet> createState() => _OrderProblemReplySheetState();
}

class _OrderProblemReplySheetState extends State<OrderProblemReplySheet> {
  final _message = TextEditingController();
  OrderProblemAnswer? _answer;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final answer = _answer;
    if (answer == null) return;
    final message = _message.text.trim();
    if (answer == OrderProblemAnswer.resolved && message.length < 3) {
      setState(() => _error = 'Expliquez au client comment le problème a été réglé.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.onSubmit(answer, message.isEmpty ? null : message);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = partnerErrorMessage(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Répondre au client', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('Il confirmera que c’est réglé. Sinon, l’équipe ELM prend le relais.', style: muted),
            const SizedBox(height: 8),
            for (final answer in OrderProblemAnswer.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                selected: _answer == answer,
                leading: Icon(_answer == answer ? Icons.radio_button_checked : Icons.radio_button_off),
                title: Text(answer.label),
                onTap: _sending ? null : () => setState(() => _answer = answer),
              ),
            // Une réponse n'agit pas sur la commande : le rappeler évite un oubli
            if (_answer == OrderProblemAnswer.redeliver)
              Text('Pensez à relancer la livraison ou à prévenir votre livreur.', style: muted)
            else if (_answer == OrderProblemAnswer.refunded)
              Text('Rendez d’abord l’argent, et enregistrez-le dans la commande.', style: muted),
            const SizedBox(height: 8),
            TextField(
              controller: _message,
              enabled: !_sending,
              maxLength: 500,
              minLines: 2,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: _answer == OrderProblemAnswer.resolved
                    ? 'Comment l’avez-vous réglé ?'
                    : 'Message au client (facultatif)',
                hintText: 'Ex : le livreur repasse demain à 10 h',
              ),
            ),
            if (_error != null) ...[const SizedBox(height: 8), FormNotice(_error!)],
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _answer == null || _sending ? null : _send,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: _sending
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Envoyer la réponse'),
            ),
          ],
        ),
      ),
    );
  }
}
