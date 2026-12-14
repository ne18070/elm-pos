import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// Motifs d'une livraison sans code — mêmes textes que le web
/// (renderer/components/orders/useDeliveryCode.tsx)
const noCodeReasons = [
  'Le client ne trouve pas son code',
  'Remise à un proche ou au gardien',
  'Téléphone du client éteint',
];

/// « Livrée » : demande le code du client si la commande en a un. Renvoie false si
/// la personne referme sans livrer ; lève les refus du serveur (à payer d'abord…).
Future<bool> deliverWithCode(BuildContext context, PartnerRepository repository, String orderId) async {
  final first = await repository.confirmDelivery(orderId);
  if (first.done) return true;
  if (!context.mounted) return false;
  final delivered = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => DeliveryCodeSheet(
      attemptsLeft: first.attemptsLeft,
      confirm: ({code, noCodeReason}) =>
          repository.confirmDelivery(orderId, code: code, noCodeReason: noCodeReason),
    ),
  );
  return delivered ?? false;
}

class DeliveryCodeSheet extends StatefulWidget {
  const DeliveryCodeSheet({super.key, required this.attemptsLeft, required this.confirm});

  final int attemptsLeft;
  final Future<HandoverResult> Function({String? code, String? noCodeReason}) confirm;

  @override
  State<DeliveryCodeSheet> createState() => _DeliveryCodeSheetState();
}

class _DeliveryCodeSheetState extends State<DeliveryCodeSheet> {
  final _code = TextEditingController();
  late int _left = widget.attemptsLeft;
  late bool _withoutCode = widget.attemptsLeft <= 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _send({String? code, String? reason}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.confirm(code: code, noCodeReason: reason);
      if (!mounted) return;
      if (result.done) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _left = result.attemptsLeft;
        _withoutCode = _left <= 0;
        _code.clear();
        if (_left > 0) _error = 'Code incorrect. Encore $_left essai${_left > 1 ? 's' : ''}.';
      });
    } catch (e) {
      if (mounted) setState(() => _error = partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _withoutCode ? _reasons(theme, scheme) : _codeForm(theme, scheme),
        ),
      ),
    );
  }

  List<Widget> _codeForm(ThemeData theme, ColorScheme scheme) => [
        Text('Code du client', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Demandez-lui les 4 chiffres affichés dans sa commande.',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _code,
          autofocus: true,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          maxLength: 4,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: theme.textTheme.headlineMedium?.copyWith(letterSpacing: 12, fontWeight: FontWeight.w700),
          decoration: InputDecoration(labelText: 'Code à 4 chiffres', counterText: '', errorText: _error),
          onChanged: (_) => setState(() {}),
          onSubmitted: (v) {
            if (v.length == 4) _send(code: v);
          },
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy || _code.text.length != 4 ? null : () => _send(code: _code.text),
          child: Text(_busy ? 'Vérification…' : 'Valider la livraison'),
        ),
        const SizedBox(height: 4),
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                    _withoutCode = true;
                    _error = null;
                  }),
          child: const Text('Le client n’a pas son code'),
        ),
      ];

  List<Widget> _reasons(ThemeData theme, ColorScheme scheme) => [
        Text('Livrer sans le code', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          '${_left <= 0 ? 'Trop de codes incorrects. ' : ''}'
          'Pourquoi ? Le motif est enregistré et le client est prévenu.',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        if (_error != null) ...[
          Text(_error!, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error)),
          const SizedBox(height: 8),
        ],
        if (_busy) const LinearProgressIndicator(),
        for (final reason in noCodeReasons) ...[
          OutlinedButton(onPressed: _busy ? null : () => _send(reason: reason), child: Text(reason)),
          const SizedBox(height: 8),
        ],
        if (_left > 0)
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                      _withoutCode = false;
                      _error = null;
                    }),
            child: const Text('Saisir le code'),
          ),
      ];
}
