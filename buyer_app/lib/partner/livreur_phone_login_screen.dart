import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/client_account.dart' show e164Phone;
import '../utils/format.dart' show examplePhoneMessage, isExamplePhone;
import '../widgets/phone_field.dart';
import 'partner_session.dart';

/// Livreur : connexion par numéro + code SMS, sans email (migration 233).
/// Le premier passage crée le compte livreur (son nom est demandé ensuite par
/// PartnerScreen) ; les commandes où un client l'a invité avec ce numéro l'attendent.
class LivreurPhoneLoginScreen extends StatefulWidget {
  const LivreurPhoneLoginScreen({super.key, required this.session});

  final PartnerSession session;

  @override
  State<LivreurPhoneLoginScreen> createState() => _LivreurPhoneLoginScreenState();
}

class _LivreurPhoneLoginScreenState extends State<LivreurPhoneLoginScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();

  /// Numéro auquel le code a été envoyé ; null : étape du numéro
  String? _sentTo;

  /// Dernier code envoyé par WhatsApp (sinon SMS) : « Renvoyer » passe par le même canal
  bool _whatsapp = false;

  /// Secondes avant de pouvoir redemander un code (chaque SMS est payant, et
  /// Supabase refuse un nouvel envoi au même numéro avant 60 s)
  int _resendIn = 0;
  Timer? _timer;

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send({bool whatsapp = false}) async {
    final e164 = e164Phone(_phone.text);
    if (e164 == null) {
      setState(() => _error = 'Numéro incomplet : 9 chiffres au Sénégal (ex. 77 123 45 67).');
      return;
    }
    if (isExamplePhone(_phone.text)) {
      setState(() => _error = examplePhoneMessage);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.sendLivreurCode(e164, whatsapp: whatsapp);
      if (!mounted) return;
      setState(() {
        _sentTo = e164;
        _whatsapp = whatsapp;
        _code.clear();
        _resendIn = 60;
      });
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) return timer.cancel();
        setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
        if (_resendIn == 0) timer.cancel();
      });
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _error = whatsapp && !_isRateLimit(e)
          ? 'Envoi par WhatsApp impossible pour ce numéro. Essayez par SMS.'
          : _message(e));
    } catch (_) {
      if (mounted) setState(() => _error = 'Envoi impossible. Vérifiez votre accès à internet et réessayez.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final to = _sentTo;
    if (to == null) return;
    if (_code.text.trim().length < 6) {
      setState(() => _error = 'Saisissez les 6 chiffres reçus par ${_whatsapp ? 'WhatsApp' : 'SMS'}.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.verifyLivreurCode(to, _code.text);
      // Session ouverte : PartnerScreen prend la suite (nom au premier passage)
      if (mounted) Navigator.of(context).pop();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } catch (_) {
      if (mounted) setState(() => _error = 'Vérification impossible. Vérifiez votre accès à internet et réessayez.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _isRateLimit(AuthException e) {
    final message = e.message.toLowerCase();
    return e.statusCode == '429' || message.contains('rate') || message.contains('seconds');
  }

  static String _message(AuthException e) {
    final message = e.message.toLowerCase();
    if (message.contains('expired') || message.contains('invalid')) {
      return 'Code incorrect ou expiré. Vérifiez le message reçu, ou demandez un nouveau code.';
    }
    if (_isRateLimit(e)) return 'Trop de demandes. Patientez une minute avant de redemander un code.';
    return 'SMS indisponible pour le moment. Réessayez plus tard.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final sentTo = _sentTo;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Je suis livreur')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
            children: [
              Text(
                sentTo == null
                    ? 'Connexion par votre numéro'
                    : 'Code envoyé par ${_whatsapp ? 'WhatsApp' : 'SMS'} au $sentTo',
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                sentTo == null
                    ? 'Pas besoin d’email : vous recevez un code par SMS. Utilisez le numéro que vos '
                        'clients connaissent : les commandes où ils vous ont choisi vous attendent.'
                    : 'Saisissez les 6 chiffres reçus. Le code expire après quelques minutes.',
                style: muted,
              ),
              const SizedBox(height: 24),
              if (sentTo == null)
                PhoneField(
                  controller: _phone,
                  decoration: const InputDecoration(labelText: 'Votre numéro', hintText: 'Ex : 77 000 00 00'),
                )
              else
                TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  maxLength: 6,
                  autofocus: true,
                  onSubmitted: (_) => _busy ? null : _verify(),
                  decoration: const InputDecoration(labelText: 'Code reçu', counterText: ''),
                ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : (sentTo == null ? _send : _verify),
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : Text(sentTo == null ? 'Recevoir le code par SMS' : 'Se connecter'),
              ),
              const SizedBox(height: 8),
              if (sentTo == null)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _send(whatsapp: true),
                  icon: const Icon(Icons.chat_outlined),
                  label: const Text('Recevoir le code par WhatsApp'),
                )
              else ...[
                TextButton(
                  onPressed: _busy || _resendIn > 0 ? null : () => _send(whatsapp: _whatsapp),
                  child: Text(_resendIn > 0 ? 'Renvoyer le code dans $_resendIn s' : 'Renvoyer le code'),
                ),
                TextButton(
                  onPressed: _busy || _resendIn > 0 ? null : () => _send(whatsapp: !_whatsapp),
                  child: Text(_whatsapp ? 'Recevoir plutôt par SMS' : 'Recevoir plutôt par WhatsApp'),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () {
                          _timer?.cancel();
                          setState(() {
                            _sentTo = null;
                            _resendIn = 0;
                            _error = null;
                          });
                        },
                  child: const Text('Changer de numéro'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
