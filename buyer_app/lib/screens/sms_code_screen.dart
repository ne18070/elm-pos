import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/client_account.dart';
import '../utils/format.dart';
import '../widgets/phone_field.dart';

/// Preuve du numéro par code SMS (migration 201) : numéro → « Envoyer le code »
/// → code à 6 chiffres. [onCode] fait le reste (vérifier le numéro du compte,
/// ou récupérer le compte) ; une [ClientCodeException] s'affiche sous le champ.
/// Renvoie le résultat de [onCode].
class SmsCodeScreen<T> extends StatefulWidget {
  const SmsCodeScreen({
    super.key,
    required this.title,
    required this.intro,
    required this.onCode,
    this.phone,
    this.submitLabel = 'Valider',
    this.onPhoneChanged,
  });

  final String title;
  final String intro;

  /// Numéro imposé (vérification du numéro du compte) ; null = à saisir
  final String? phone;
  final String submitLabel;

  /// Numéro du compte corrigé ici (faute de frappe : le code n'arriverait jamais) :
  /// appelé avant l'envoi du code au nouveau numéro. null = [phone] ne se change pas.
  final Future<void> Function(String phone)? onPhoneChanged;
  final Future<T> Function(String phone, String code) onCode;

  @override
  State<SmsCodeScreen<T>> createState() => _SmsCodeScreenState<T>();
}

class _SmsCodeScreenState<T> extends State<SmsCodeScreen<T>> {
  late final _phone = TextEditingController(text: widget.phone ?? '');
  final _code = TextEditingController();

  /// Numéro du compte, tel que [SmsCodeScreen.onPhoneChanged] l'a laissé
  late String? _accountPhone = widget.phone;
  bool get _canEditPhone => widget.phone == null || widget.onPhoneChanged != null;

  /// Numéro auquel le code a été envoyé (null = pas encore envoyé)
  String? _sentTo;
  bool _busy = false;
  String? _error;

  /// Canal du dernier envoi : SMS (RCS si le téléphone le gère) ou WhatsApp
  bool _whatsapp = false;

  /// Délai avant de pouvoir redemander un code (limite de Supabase Auth)
  int _resendIn = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send({bool whatsapp = false}) async {
    final phone = _sentTo ?? withCountryCode(_phone.text);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final onPhoneChanged = widget.onPhoneChanged;
      if (onPhoneChanged != null && phone != _accountPhone) {
        if (e164Phone(phone) == null || digitsOnly(phone).length < 9) {
          throw const ClientCodeException('Numéro incomplet : 9 chiffres minimum, ex. 77 000 00 00.');
        }
        if (isExamplePhone(phone)) throw const ClientCodeException(examplePhoneMessage);
        await onPhoneChanged(phone);
        _accountPhone = phone;
        if (!mounted) return;
      }
      await ClientAccount.instance.sendSmsCode(phone, whatsapp: whatsapp);
      if (!mounted) return;
      setState(() {
        _whatsapp = whatsapp;
        _sentTo = phone;
        _code.clear();
        _resendIn = 60;
      });
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) return timer.cancel();
        setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
        if (_resendIn == 0) timer.cancel();
      });
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Envoi impossible. Vérifiez votre connexion et réessayez.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    final code = _code.text.replaceAll(RegExp(r'\D'), '');
    if (code.length < 6) {
      setState(() => _error = 'Saisissez les 6 chiffres du code reçu.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.onCode(_sentTo!, code);
      if (mounted) Navigator.of(context).pop(result);
    } on ClientCodeException catch (e) {
      if (mounted) setState(() => _error = e.message);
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
    final sent = _sentTo != null;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
          children: [
            Text(
              sent ? 'Code envoyé ${_whatsapp ? 'sur WhatsApp' : 'par SMS'} au $_sentTo' : widget.intro,
              style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),
            if (!sent) ...[
              PhoneField(
                controller: _phone,
                enabled: _canEditPhone,
                autofocus: widget.phone == null,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _busy ? null : _send(),
                decoration: InputDecoration(
                  labelText: 'Votre numéro',
                  hintText: 'Ex : 77 123 45 67',
                  errorText: _error,
                  errorMaxLines: 4,
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _send,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Text('Recevoir un code par SMS'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _send(whatsapp: true),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                icon: const Icon(Icons.chat_outlined),
                label: const Text('Recevoir le code sur WhatsApp'),
              ),
            ] else ...[
              TextField(
                controller: _code,
                autofocus: true,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                onChanged: (value) {
                  if (_error != null) setState(() => _error = null);
                  if (value.length == 6 && !_busy) _submit();
                },
                style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 8, fontWeight: FontWeight.w700),
                decoration: InputDecoration(
                  labelText: _whatsapp ? 'Code reçu sur WhatsApp' : 'Code reçu par SMS',
                  hintText: '123456',
                  errorText: _error,
                  errorMaxLines: 5,
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _submit,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : Text(widget.submitLabel),
              ),
              const SizedBox(height: 8),
              // Pas reçu : même canal, ou l'autre (WhatsApp absent, SMS bloqué…)
              TextButton(
                onPressed: _busy || _resendIn > 0 ? null : () => _send(whatsapp: _whatsapp),
                child: Text(_resendIn > 0 ? 'Renvoyer le code dans $_resendIn s' : 'Renvoyer le code'),
              ),
              TextButton(
                onPressed: _busy || _resendIn > 0 ? null : () => _send(whatsapp: !_whatsapp),
                child: Text(_whatsapp ? 'Recevoir plutôt par SMS' : 'Recevoir plutôt sur WhatsApp'),
              ),
              if (_canEditPhone)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            _phone.text = _sentTo ?? _phone.text;
                            _sentTo = null;
                            _error = null;
                          }),
                  child: const Text('Changer de numéro'),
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
                        'Ne donnez jamais ce code à personne, même à quelqu’un qui dit appeler de la part '
                        'd’ELM ou d’une boutique. Il ne se saisit que dans cette app.',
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
