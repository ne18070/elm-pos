import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:passkeys/types.dart' hide TimeoutException;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/client_account.dart';
import '../services/push_service.dart';
import '../utils/server_message.dart';
import 'sms_code_screen.dart';

/// Issue de la vérification du numéro par SMS (« Vérifier mon numéro »)
enum PhoneVerifyResult { verified, inUse }

/// Vérifie le numéro du compte avec le code reçu. Numéro déjà vérifié sur un
/// autre compte utilisé récemment (`phone_in_use`, migration 201) :
/// [PhoneVerifyResult.inUse], pour proposer de rejoindre ce compte
/// ([confirmJoinPhoneInUse]) ; les autres refus remontent à [SmsCodeScreen].
Future<PhoneVerifyResult> verifyAccountPhone(String code) async {
  try {
    await ClientAccount.instance.verifyPhone(code);
    return PhoneVerifyResult.verified;
  } on ClientCodeException catch (e) {
    if (e.phoneInUse) return PhoneVerifyResult.inUse;
    rethrow;
  }
}

/// Le numéro appartient déjà à un compte ELM utilisé sur un autre téléphone :
/// ce téléphone doit rejoindre ce compte (« J'ai déjà un compte »), pas en
/// garder un second. Renvoie true si le client accepte d'ouvrir cet écran.
Future<bool> confirmJoinPhoneInUse(BuildContext context, String phone) async {
  final join = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Ce numéro a déjà un compte'),
      content: Text(
        'Le $phone est déjà vérifié sur un compte ELM utilisé sur un autre téléphone. '
        'Rejoignez ce compte : vous retrouvez vos boutiques et « Mon espace » sur ce téléphone.\n\n'
        'Il vous faut le code affiché par l’autre téléphone (« Mon compte client › Ajouter un téléphone »), '
        'votre code de secours, votre clé d’accès, ou à défaut un SMS.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Annuler')),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Rejoindre mon compte')),
      ],
    ),
  );
  return join == true;
}

/// « J'ai déjà un compte » (migration 199) : ce téléphone rejoint le compte
/// client avec le code de TRANSFERT affiché par un autre téléphone du compte
/// (8 caractères, 10 min) ou le code de SECOURS noté par le client
/// (16 caractères). Boutiques liées et « Mon espace » suivent.
///
/// Jamais par un code boutique : une boutique ne doit pas pouvoir ouvrir tout
/// le compte d'un client.
///
/// Renvoie true quand le téléphone a rejoint le compte.
class JoinAccountScreen extends StatefulWidget {
  const JoinAccountScreen({super.key});

  @override
  State<JoinAccountScreen> createState() => _JoinAccountScreenState();
}

class _JoinAccountScreenState extends State<JoinAccountScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  /// Le téléphone gère les clés d'accès (sinon le bouton n'est pas proposé)
  bool _passkeys = false;
  bool _passkeyBusy = false;
  String? _passkeyError;

  /// Récupération par SMS en cours depuis ce téléphone (gardée côté serveur :
  /// elle se retrouve en rouvrant cet écran) — délai de sécurité restant
  Duration? _smsWait;
  DateTime? _smsWaitCheckedAt;
  bool _smsCancelled = false;
  bool _smsBusy = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    ClientAccount.instance.passkeysAvailable().then((ok) {
      if (mounted) setState(() => _passkeys = ok);
    });
    _checkSmsRecovery();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _smsWait != null) setState(() {});
    });
  }

  /// Délai restant, décompté localement entre deux vérifications
  Duration? get _smsRemaining {
    final wait = _smsWait;
    final at = _smsWaitCheckedAt;
    if (wait == null || at == null) return null;
    final left = wait - DateTime.now().difference(at);
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _checkSmsRecovery({bool complete = false}) async {
    try {
      final status = await ClientAccount.instance.recoveryStatus();
      if (!mounted) return;
      setState(() {
        _smsCancelled = status.status == 'cancelled';
        _smsWait = status.status == 'pending' ? status.wait : null;
        _smsWaitCheckedAt = DateTime.now();
      });
      // Délai fini (ou presque, l'horloge du téléphone peut avancer) : le
      // serveur tranche, et explique s'il faut encore patienter
      if (complete && status.status == 'pending' && status.wait < const Duration(minutes: 1)) {
        await _completeSms();
      }
    } catch (_) {
      // Hors ligne : l'état sera relu à la prochaine ouverture
    }
  }

  Future<void> _completeSms() async {
    setState(() => _smsBusy = true);
    try {
      await ClientAccount.instance.completeRecovery();
      await PushService.instance.refreshSubscriptions();
      if (mounted) Navigator.of(context).pop(true);
    } on ClientCodeException catch (e) {
      if (mounted) _toast(e.message);
      await _checkSmsRecovery();
    } catch (_) {
      if (mounted) _toast('Connexion impossible. Vérifiez le réseau et réessayez.');
    } finally {
      if (mounted) setState(() => _smsBusy = false);
    }
  }

  Future<void> _useSms() async {
    final push = PushService.instance;
    final token = await push.deviceToken();
    if (!mounted) return;
    // null : écran fermé sans code ; joined : compte repris ; sinon délai restant
    final outcome = await Navigator.of(context).push<({bool joined, Duration wait})>(
      MaterialPageRoute(
        builder: (_) => SmsCodeScreen<({bool joined, Duration wait})>(
          title: 'Retrouver par SMS',
          intro: 'Saisissez le numéro que vous aviez vérifié dans votre compte ELM. '
              'Vous recevez un code par SMS.',
          submitLabel: 'Retrouver mon compte',
          onCode: (phone, code) async {
            final wait = await ClientAccount.instance
                .recoverBySms(phone, code, fcmToken: token, platform: token == null ? null : push.platform);
            return (joined: wait == null, wait: wait ?? Duration.zero);
          },
        ),
      ),
    );
    if (outcome == null || !mounted) return;
    if (outcome.joined) {
      await PushService.instance.refreshSubscriptions();
      if (mounted) Navigator.of(context).pop(true);
      return;
    }
    final wait = outcome.wait;
    setState(() {
      _smsCancelled = false;
      _smsWait = wait;
      _smsWaitCheckedAt = DateTime.now();
    });
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 5)));
  }

  static String _hours(Duration d) {
    if (d.inMinutes < 60) return '${d.inMinutes.clamp(1, 59)} min';
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
  }

  Future<void> _usePasskey() async {
    setState(() {
      _passkeyBusy = true;
      _passkeyError = null;
    });
    try {
      final push = PushService.instance;
      final token = await push.deviceToken();
      await ClientAccount.instance.joinWithPasskey(fcmToken: token, platform: token == null ? null : push.platform);
      await PushService.instance.refreshSubscriptions();
      if (mounted) Navigator.of(context).pop(true);
    } on PasskeyAuthCancelledException {
      // Fermé par le client : rien à dire
    } on MissingGoogleSignInException {
      if (mounted) setState(() => _passkeyError = 'Connectez votre compte Google au téléphone, puis réessayez.');
    } on NoCredentialsAvailableException {
      if (mounted) {
        setState(() => _passkeyError = 'Aucune clé d’accès ELM sur ce téléphone. Utilisez un code ci-dessous.');
      }
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _passkeyError = e.message);
    } on AuthenticatorException {
      if (mounted) setState(() => _passkeyError = 'Clé d’accès indisponible sur ce téléphone. Utilisez un code.');
    } catch (_) {
      if (mounted) setState(() => _passkeyError = 'Connexion impossible. Vérifiez le réseau et réessayez.');
    } finally {
      if (mounted) setState(() => _passkeyBusy = false);
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _code.dispose();
    super.dispose();
  }

  String get _cleanCode => _code.text.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  Future<void> _submit() async {
    final code = _cleanCode;
    if (code.length != 8 && code.length != 16) {
      setState(() => _error = 'Saisissez le code de transfert (8 caractères) '
          'ou votre code de secours (16 caractères).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final push = PushService.instance;
      final token = await push.deviceToken();
      await ClientAccount.instance.joinAccount(code, fcmToken: token, platform: token == null ? null : push.platform);
      // « Mon espace » récupéré : notifications de ses suivis sur ce téléphone
      await PushService.instance.refreshSubscriptions();
      if (mounted) Navigator.of(context).pop(true);
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() => _error = clientServerMessage(e, fallback: 'Ce code n’a pas pu être vérifié. Réessayez.'));
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Connexion impossible. Vérifiez le réseau et réessayez.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('J’ai déjà un compte')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
          children: [
            Text('Retrouvez votre compte', style: theme.textTheme.headlineSmall),
            if (_smsWait != null) ...[
              const SizedBox(height: 16),
              _SmsWaitCard(
                remaining: _smsRemaining ?? Duration.zero,
                busy: _smsBusy,
                hours: _hours,
                onCheck: () => _checkSmsRecovery(complete: true),
              ),
            ] else if (_smsCancelled) ...[
              const SizedBox(height: 16),
              Card(
                color: scheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    'Votre récupération par SMS a été refusée depuis un téléphone du compte. '
                    'Utilisez votre code de secours ou votre clé d’accès.',
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
              ),
            ],
            if (_passkeys) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _passkeyBusy || _busy ? null : _usePasskey,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: _passkeyBusy
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Icon(Icons.fingerprint_rounded),
                label: const Text('Utiliser ma clé d’accès'),
              ),
              if (_passkeyError != null) ...[
                const SizedBox(height: 8),
                Text(_passkeyError!, style: TextStyle(color: scheme.error)),
              ],
              const SizedBox(height: 20),
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text('ou avec un code', style: theme.textTheme.bodySmall),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Text(
              'Sur votre ancien téléphone : « Mon compte client › Ajouter un téléphone » affiche un code '
              'de 8 caractères. Ancien téléphone perdu : saisissez votre code de secours.',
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
                LengthLimitingTextInputFormatter(24),
              ],
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _busy ? null : _submit(),
              style: theme.textTheme.titleLarge?.copyWith(letterSpacing: 2, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                labelText: 'Code de transfert ou de secours',
                hintText: 'K7P3-QX9M',
                errorText: _error,
                errorMaxLines: 4,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _busy ? null : _submit,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              child: _busy
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Text('Retrouver mon compte'),
            ),
            if (_smsWait == null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy || _smsBusy ? null : _useSms,
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                icon: const Icon(Icons.sms_outlined),
                label: const Text('Plus de code ? Par SMS'),
              ),
              const SizedBox(height: 4),
              Text(
                'Seulement si vous aviez vérifié votre numéro. Par sécurité, votre compte arrive après un '
                'délai (24 à 72 h) et vos autres téléphones sont prévenus.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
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
                        'Ces codes ouvrent votre compte : ne les donnez à personne, pas même à une boutique '
                        'ou à quelqu’un qui dit appeler de la part d’ELM.',
                        style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Récupération par SMS en attente : délai de sécurité restant (les téléphones
/// du compte ont été prévenus et peuvent refuser)
class _SmsWaitCard extends StatelessWidget {
  const _SmsWaitCard({
    required this.remaining,
    required this.busy,
    required this.hours,
    required this.onCheck,
  });

  final Duration remaining;
  final bool busy;
  final String Function(Duration) hours;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ready = remaining == Duration.zero;
    return Card(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.hourglass_top_rounded, color: scheme.onTertiaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    ready ? 'Votre compte est prêt' : 'Compte disponible dans ${hours(remaining)}',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(color: scheme.onTertiaryContainer, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              ready
                  ? 'Le délai de sécurité est terminé. Vos autres téléphones seront déconnectés.'
                  : 'Numéro vérifié. Par sécurité (vol de carte SIM), votre compte arrive après ce délai : '
                      'vos autres téléphones ont été prévenus. Revenez sur cet écran à la fin du délai.',
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onTertiaryContainer),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : onCheck,
              child: busy
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Text(ready ? 'Retrouver mon compte' : 'Vérifier maintenant'),
            ),
          ],
        ),
      ),
    );
  }
}
