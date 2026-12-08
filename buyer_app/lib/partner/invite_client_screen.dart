import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../utils/format.dart';
import 'partner_models.dart';
import 'partner_repository.dart';
import 'partner_widgets.dart';

/// « Inviter un client à distance » (migration 191) : pour le client qui ne peut
/// pas venir montrer son code au comptoir. La boutique crée un CODE pour le numéro
/// du client et le lui envoie (WhatsApp, SMS) ou le lui dicte ; le client le saisit
/// dans « Mon code client › J'ai un code boutique ».
///
/// Jamais de lien : beaucoup de clients n'ouvrent plus les liens (arnaques), et un
/// faux message sans lien n'a rien à toucher. Le code n'est envoyé qu'au numéro
/// invité : qui le saisit reçoit les commandes et ordres de ce numéro.
class InviteClientScreen extends StatefulWidget {
  const InviteClientScreen({
    super.key,
    required this.repository,
    required this.business,
    this.initialPhone,
    this.initialName,
  });

  final PartnerRepository repository;
  final PartnerBusiness business;

  /// Pré-rempli depuis un ordre de travail
  final String? initialPhone;
  final String? initialName;

  @override
  State<InviteClientScreen> createState() => _InviteClientScreenState();
}

class _InviteClientScreenState extends State<InviteClientScreen> {
  late final _phone = TextEditingController(text: widget.initialPhone?.trim() ?? '');
  late final _name = TextEditingController(text: widget.initialName?.trim() ?? '');
  String? _phoneError;
  bool _creating = false;
  ClientInvite? _invite;

  @override
  void dispose() {
    _phone.dispose();
    _name.dispose();
    super.dispose();
  }

  /// Sans aucun lien : le code et le chemin dans l'app suffisent
  String get _message {
    final invite = _invite!;
    final name = _name.text.trim();
    return '${name.isEmpty ? 'Bonjour' : 'Bonjour $name'}, ${widget.business.name} vous invite à suivre '
        'vos commandes et réparations dans l’app ELM Boutique, sans vous déplacer.\n\n'
        'Dans l’app : menu ⋮ › Mon code client › « J’ai un code boutique », puis saisissez :\n'
        '*${invite.display}* (valable 7 jours)\n\n'
        'Pas encore l’app ? Cherchez « ELM Boutique » sur Play Store ou App Store.\n'
        'Ce message ne contient aucun lien : n’ouvrez jamais un lien reçu en notre nom.';
  }

  Future<void> _create() async {
    final phone = _phone.text.trim();
    if (digitsOnly(phone).length < 8) {
      setState(() => _phoneError = 'Saisissez le numéro du client (8 chiffres minimum).');
      return;
    }
    setState(() {
      _phoneError = null;
      _creating = true;
    });
    try {
      final invite = await widget.repository.createClientInvite(
        widget.business.id,
        phone,
        name: _name.text.trim(),
      );
      if (mounted) setState(() => _invite = invite);
    } catch (e) {
      if (mounted) showPartnerToast(context, partnerErrorMessage(e));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  /// Directement dans la conversation de CE numéro : le code vaut pour lui
  Future<void> _sendWhatsApp() => openExternal(
        context,
        Uri.parse('https://wa.me/${whatsAppNumber(_invite!.phone)}?text=${Uri.encodeComponent(_message)}'),
      );

  Future<void> _sendSms() => openExternal(
        context,
        Uri(scheme: 'sms', path: _invite!.phone, queryParameters: {'body': _message}),
      );

  Future<void> _call() => openExternal(context, Uri(scheme: 'tel', path: _invite!.phone));

  Future<void> _shareOther() => SharePlus.instance.share(ShareParams(text: _message));

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _message));
    if (mounted) showPartnerToast(context, 'Message copié.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Inviter un client')),
      body: SafeArea(child: _invite == null ? _buildForm() : _buildCode(_invite!)),
    );
  }

  Widget _buildForm() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text('Le client ne peut pas venir ?', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          'Créez un code d’invitation pour son numéro. Il le saisit dans l’app ELM Boutique : ses '
          'commandes et réparations chez ${widget.business.name} y arrivent ensuite, avec les notifications.',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          textInputAction: TextInputAction.next,
          autofocus: widget.initialPhone == null,
          onChanged: (_) {
            if (_phoneError != null) setState(() => _phoneError = null);
          },
          decoration: InputDecoration(
            labelText: 'Numéro du client',
            hintText: '77 123 45 67',
            prefixIcon: const Icon(Icons.phone_outlined),
            errorText: _phoneError,
            helperText: 'Ses commandes et ordres enregistrés à ce numéro lui seront envoyés.',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _creating ? null : _create(),
          decoration: const InputDecoration(
            labelText: 'Nom du client (facultatif)',
            prefixIcon: Icon(Icons.person_outline_rounded),
          ),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _creating ? null : _create,
          icon: _creating
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.pin_outlined),
          label: const Text('Créer le code d’invitation'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.shield_outlined, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Donnez ce code uniquement à ce numéro : la personne qui le saisit reçoit les commandes '
                'et ordres de ce numéro. Valable 7 jours, utilisable une seule fois. Aucun lien n’est envoyé.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCode(ClientInvite invite) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      children: [
        Text('Code d’invitation', textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 20),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: SelectableText(
            invite.display,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 4,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Pour le ${invite.phone} · valable 7 jours. Le client le saisit dans l’app : menu ⋮ › '
          'Mon code client › « J’ai un code boutique ».',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _sendWhatsApp,
          icon: const Icon(Icons.chat_outlined),
          label: const Text('Envoyer sur son WhatsApp'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _call,
                icon: const Icon(Icons.call_outlined),
                label: const Text('Dicter'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _sendSms,
                icon: const Icon(Icons.sms_outlined),
                label: const Text('SMS'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _copy,
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copier'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Center(
          child: TextButton.icon(
            onPressed: _shareOther,
            icon: const Icon(Icons.ios_share_rounded, size: 18),
            label: const Text('Autre application'),
          ),
        ),
        const SizedBox(height: 16),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Terminer')),
      ],
    );
  }
}
