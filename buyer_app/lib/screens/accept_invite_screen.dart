import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/boutique_repository.dart';
import '../data/client_account.dart';
import '../data/local_store.dart';
import '../services/push_service.dart';
import '../utils/format.dart';
import '../widgets/common.dart';
import 'client_account_screen.dart';

/// « J'ai un code boutique » (migration 191) : le client qui ne peut pas se
/// déplacer saisit le code d'invitation que la boutique lui a envoyé ou dicté, et
/// lie son app sans montrer son code au comptoir. Sans compte client, il le crée
/// ici (nom + numéro) avant d'accepter.
///
/// Uniquement un code saisi à la main : aucun lien à ouvrir, rien qu'un faux
/// message puisse imiter.
class AcceptInviteScreen extends StatefulWidget {
  const AcceptInviteScreen({super.key, required this.repository, required this.store});

  final BoutiqueRepository? repository;
  final LocalStore store;

  @override
  State<AcceptInviteScreen> createState() => _AcceptInviteScreenState();
}

class _AcceptInviteScreenState extends State<AcceptInviteScreen> {
  final _account = ClientAccount.instance;
  final _formKey = GlobalKey<FormState>();
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();

  bool _checking = false;
  String? _codeError;
  ClientInviteInfo? _info;
  bool _accepting = false;
  String? _acceptError;
  AcceptedInvite? _accepted;

  @override
  void initState() {
    super.initState();
    _account.load();
  }

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  String get _cleanCode => _code.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  Future<void> _check() async {
    if (_cleanCode.length != 8) {
      setState(() => _codeError = 'Le code a 8 caractères (ex. K7P3-QX9M).');
      return;
    }
    setState(() {
      _checking = true;
      _codeError = null;
    });
    try {
      final info = await _account.inviteInfo(_cleanCode);
      if (!mounted) return;
      setState(() {
        _info = info;
        if (!_account.hasAccount && _name.text.isEmpty) _name.text = info.clientName ?? '';
      });
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _codeError = e.message);
    } catch (_) {
      if (mounted) setState(() => _codeError = 'Vérification impossible. Vérifiez votre connexion.');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _accept() async {
    final hasAccount = _account.hasAccount;
    if (!hasAccount && !_formKey.currentState!.validate()) return;
    setState(() {
      _accepting = true;
      _acceptError = null;
    });
    try {
      // Permission de notification demandée ici : c'est tout l'intérêt de la liaison
      final push = PushService.instance;
      final token = await push.deviceToken();
      if (!hasAccount) {
        await _account.register(_name.text.trim(), _phone.text.trim(),
            fcmToken: token, platform: token == null ? null : push.platform);
      }
      final accepted = await _account.acceptInvite(_cleanCode);
      // Ordres de la boutique dans « Mes suivis » tout de suite
      try {
        await _account.overview();
      } catch (_) {
        // Synchro au prochain passage
      }
      if (mounted) setState(() => _accepted = accepted);
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _acceptError = e.message);
    } on PostgrestException catch (e) {
      if (mounted) setState(() => _acceptError = e.message);
    } catch (_) {
      if (mounted) setState(() => _acceptError = 'Connexion impossible. Vérifiez le réseau et réessayez.');
    } finally {
      if (mounted) setState(() => _accepting = false);
    }
  }

  void _openAccount() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ClientAccountScreen(store: widget.store, repository: widget.repository),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accepted = _accepted;
    final info = _info;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Code boutique'),
        leading: info != null && accepted == null
            ? IconButton(
                tooltip: 'Changer de code',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => setState(() {
                  _info = null;
                  _acceptError = null;
                }),
              )
            : null,
      ),
      body: SafeArea(
        child: accepted != null
            ? _buildDone(accepted)
            : info != null
                ? _buildInvite(info)
                : _buildCodeEntry(),
      ),
    );
  }

  Widget _buildCodeEntry() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
      children: [
        Text('Saisissez le code de la boutique', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          'La boutique vous a envoyé ou dicté un code de 8 caractères. Vos commandes et réparations '
          'chez elle arriveront ensuite ici, sans vous déplacer.',
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _code,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9 -]')),
            LengthLimitingTextInputFormatter(11),
          ],
          onChanged: (_) {
            if (_codeError != null) setState(() => _codeError = null);
          },
          onSubmitted: (_) => _checking ? null : _check(),
          style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 3, fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            labelText: 'Code boutique',
            hintText: 'K7P3-QX9M',
            errorText: _codeError,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _checking ? null : _check,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          child: _checking
              ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
              : const Text('Continuer'),
        ),
        const SizedBox(height: 20),
        Card(
          color: scheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, color: scheme.onSecondaryContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'ELM ne vous envoie jamais de lien. Une boutique vous donne seulement un code à saisir '
                    'ici. Un message avec un lien « ELM » est une arnaque : ne l’ouvrez pas.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInvite(ClientInviteInfo info) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = _account.profile;
    final hint = info.phoneHint;
    // Compte à un autre numéro que celui invité : le dire, sans bloquer (la
    // boutique peut avoir un ancien numéro du client)
    final otherNumber = profile != null &&
        hint != null &&
        hint.length == 4 &&
        !digitsOnly(profile.phone).endsWith(hint);

    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
        children: [
          Center(child: BoutiqueLogo(url: info.logoUrl, size: 72)),
          const SizedBox(height: 16),
          Text(
            'Lier votre app à ${info.businessName} ?',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'Vos commandes, réparations et services chez ${info.businessName} arriveront dans cette app, '
            'avec une notification à chaque étape.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (hint != null && hint.length == 4) ...[
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: const Icon(Icons.phone_outlined),
                title: Text('Numéro se terminant par ${hint.substring(0, 2)} ${hint.substring(2)}'),
                subtitle: const Text('Le numéro que la boutique a pour vous'),
              ),
            ),
          ],
          if (otherNumber)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Votre compte est au ${profile.phone}. Vous recevrez quand même ce que la boutique '
                'enregistre à son numéro.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Vous ne connaissez pas cette boutique ? N’acceptez pas.',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (profile == null) ...[
            const SizedBox(height: 20),
            Text('Vos coordonnées', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.name],
              decoration: const InputDecoration(labelText: 'Nom complet', hintText: 'Ex : Awa Diop'),
              validator: (v) => (v ?? '').trim().length < 2 ? 'Indiquez votre nom (2 caractères minimum).' : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.telephoneNumber],
              onFieldSubmitted: (_) => _accepting ? null : _accept(),
              decoration: const InputDecoration(
                labelText: 'Votre téléphone',
                hintText: 'Ex : 77 123 45 67',
                helperText: 'Le numéro que vous donnez aux boutiques',
              ),
              validator: (v) => digitsOnly(v ?? '').length < 8
                  ? 'Numéro incomplet : 9 chiffres au Sénégal (ex. 77 123 45 67).'
                  : null,
            ),
          ],
          if (_acceptError != null) ...[
            const SizedBox(height: 14),
            Text(_acceptError!, style: TextStyle(color: scheme.error)),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _accepting ? null : _accept,
            icon: _accepting
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.link_rounded),
            label: Text('Lier mon app à ${info.businessName}'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
          const SizedBox(height: 12),
          Text(
            'Vous pourrez délier la boutique à tout moment depuis « Mon code client ».',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildDone(AcceptedInvite accepted) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final orders = accepted.openOrders;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, size: 64, color: scheme.primary),
            const SizedBox(height: 16),
            Text('App liée à ${accepted.businessName}',
                textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              orders == 0
                  ? 'Vos prochaines commandes et réparations chez elle arriveront dans « Mon espace ».'
                  : '$orders ordre${orders > 1 ? 's' : ''} en cours ${orders > 1 ? 'sont' : 'est'} déjà dans '
                      '« Mon espace », et les suivants y arriveront aussi.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 28),
            FilledButton(onPressed: _openAccount, child: const Text('Voir mes boutiques liées')),
            const SizedBox(height: 8),
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Terminer')),
          ],
        ),
      ),
    );
  }
}
