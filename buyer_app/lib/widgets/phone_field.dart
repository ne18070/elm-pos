import 'package:flutter/material.dart';

import '../utils/format.dart';

/// Champ téléphone : l'indicatif +221 est ajouté sous les yeux de l'utilisateur
/// quand il quitte le champ ([withCountryCode]) ; un numéro d'un autre pays reste
/// tel quel. À l'envoi, l'écran relit le numéro par [withCountryCode] (le champ
/// peut encore avoir le focus).
class PhoneField extends StatefulWidget {
  const PhoneField({
    super.key,
    required this.controller,
    required this.decoration,
    this.validator,
    this.readOnly = false,
    this.enabled = true,
    this.autofocus = false,
    this.autofill = true,
    this.textInputAction = TextInputAction.next,
    this.onFieldSubmitted,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final FormFieldValidator<String>? validator;
  final bool readOnly;
  final bool enabled;
  final bool autofocus;

  /// Propose le numéro du téléphone (pas pour un second numéro)
  final bool autofill;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onFieldSubmitted;

  @override
  State<PhoneField> createState() => _PhoneFieldState();
}

class _PhoneFieldState extends State<PhoneField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (_focus.hasFocus || widget.readOnly) return;
    final phone = withCountryCode(widget.controller.text);
    if (phone != widget.controller.text) widget.controller.text = phone;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: widget.controller,
        focusNode: _focus,
        readOnly: widget.readOnly,
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        keyboardType: TextInputType.phone,
        textInputAction: widget.textInputAction,
        autofillHints: widget.autofill ? const [AutofillHints.telephoneNumber] : null,
        onFieldSubmitted: widget.onFieldSubmitted,
        decoration: widget.decoration,
        validator: widget.validator,
      );
}

/// Second numéro facultatif : vide accepté, sinon complet et différent du premier
String? validateSecondPhone(String? value, String firstPhone) {
  final digits = digitsOnly(value ?? '');
  if (digits.isEmpty) return null;
  if (digits.length < 7) return 'Numéro incomplet : complétez-le ou laissez vide.';
  if (digitsOnly(withCountryCode(value!)) == digitsOnly(withCountryCode(firstPhone))) {
    return 'Indiquez un autre numéro que le premier.';
  }
  return null;
}
