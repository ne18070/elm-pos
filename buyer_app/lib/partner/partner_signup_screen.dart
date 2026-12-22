import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../data/local_store.dart';
import '../widgets/contact_sheet.dart';
import 'partner_repository.dart';
import 'partner_session.dart';

/// Nom de boutique saisi à l'inscription, repris à la première connexion si l'email
/// devait d'abord être confirmé (pas de session pour créer la boutique tout de suite).
const pendingBusinessNameKey = 'partner_pending_business_name';

/// Activité choisie à l'inscription, reprise avec le nom (même cas).
const pendingBusinessKindKey = 'partner_pending_business_kind';

/// Identifiant de la création en cours (create_business_with_trial, migration 256) :
/// gardé jusqu'à la réponse, il fait renvoyer l'établissement déjà créé quand la
/// réponse s'est perdue, au lieu d'en créer un second. Effacé seulement après succès.
const pendingBusinessRequestKey = 'partner_pending_business_request';

/// Identifiant de la création en cours, créé au premier essai puis réutilisé
Future<String> pendingBusinessRequestId() async {
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString(pendingBusinessRequestKey);
  if (saved != null && saved.isNotEmpty) return saved;
  final id = LocalStore.newRequestId();
  await prefs.setString(pendingBusinessRequestKey, id);
  return id;
}

/// Établissement créé : la prochaine création sera une nouvelle création
Future<void> clearPendingBusiness() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(pendingBusinessNameKey);
  await prefs.remove(pendingBusinessKindKey);
  await prefs.remove(pendingBusinessRequestKey);
}

/// Activité de l'établissement créé depuis l'app (secteur de create_business_v2).
enum BusinessKind {
  boutique('boutique', 'Boutique', 'Je vends des produits', Icons.storefront_outlined),
  services('services', 'Services', 'Atelier, garage, salon, réparation…', Icons.handyman_outlined);

  const BusinessKind(this.sector, this.label, this.hint, this.icon);

  final String sector;
  final String label;
  final String hint;
  final IconData icon;

  static BusinessKind fromSector(String? sector) =>
      BusinessKind.values.firstWhere((k) => k.sector == sector, orElse: () => BusinessKind.boutique);
}

/// Choix « Boutique / Services » : deux grandes cartes, une seule sélectionnée.
class BusinessKindPicker extends StatelessWidget {
  const BusinessKindPicker({super.key, required this.value, required this.onChanged});

  final BusinessKind value;
  final ValueChanged<BusinessKind> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Votre activité', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final kind in BusinessKind.values) ...[
              if (kind != BusinessKind.values.first) const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  selected: kind == value,
                  button: true,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => onChanged(kind),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      constraints: const BoxConstraints(minHeight: 96),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: kind == value ? scheme.primaryContainer : null,
                        border: Border.all(
                          color: kind == value ? scheme.primary : scheme.outlineVariant,
                          width: kind == value ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(kind.icon, color: kind == value ? scheme.primary : scheme.onSurfaceVariant),
                          const SizedBox(height: 6),
                          Text(kind.label, style: theme.textTheme.titleSmall),
                          const SizedBox(height: 2),
                          Text(
                            kind.hint,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// Inscription d'une nouvelle boutique : compte + boutique en essai gratuit.
class PartnerSignupScreen extends StatefulWidget {
  const PartnerSignupScreen({super.key, required this.session});

  final PartnerSession session;

  @override
  State<PartnerSignupScreen> createState() => _PartnerSignupScreenState();
}

class _PartnerSignupScreenState extends State<PartnerSignupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _businessName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  BusinessKind _kind = BusinessKind.boutique;
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  /// Email à confirmer : l'écran affiche alors la marche à suivre
  String? _awaitingConfirmation;

  @override
  void dispose() {
    _businessName.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final email = _email.text.trim().toLowerCase();
    final name = _businessName.text.trim();
    try {
      if (await widget.session.emailExists(email)) {
        setState(() => _error = 'Un compte existe déjà avec cet email. Connectez-vous plutôt.');
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(pendingBusinessNameKey, name);
      await prefs.setString(pendingBusinessKindKey, _kind.sector);
      // Nouveau compte = nouvelle création (jamais l'identifiant d'un essai précédent)
      await prefs.remove(pendingBusinessRequestKey);

      final signedIn = await widget.session.signUp(email, _password.text, businessName: name, sector: _kind.sector);
      if (!signedIn) {
        if (mounted) setState(() => _awaitingConfirmation = email);
        return;
      }
      try {
        await PartnerRepository(widget.session.client)
            .createBusiness(name, sector: _kind.sector, requestId: await pendingBusinessRequestId());
        await clearPendingBusiness();
      } catch (_) {
        // Le compte existe et la session est ouverte : « réessayer » ici répondrait
        // « un compte existe déjà ». PartnerScreen, sans établissement, propose de le
        // créer avec le nom gardé, et le même identifiant ne le crée jamais deux fois.
      }
      // La session est ouverte : PartnerScreen affiche l'espace de l'établissement
      if (mounted) Navigator.of(context).pop();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _authMessage(e));
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Inscription impossible. Vérifiez votre connexion et réessayez.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _authMessage(AuthException e) {
    final message = e.message.toLowerCase();
    if (message.contains('already registered') || message.contains('already been registered')) {
      return 'Un compte existe déjà avec cet email. Connectez-vous plutôt.';
    }
    if (message.contains('password')) return 'Mot de passe refusé : 6 caractères minimum.';
    if (message.contains('email')) return 'Adresse email refusée. Vérifiez-la, ex. boutique@mail.com.';
    return 'Inscription refusée : ${e.message}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    if (_awaitingConfirmation != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Créer ma boutique')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 40, 20, 24),
            children: [
              Icon(Icons.mark_email_unread_outlined, size: 48, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text('Confirmez votre email', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                'Nous avons envoyé un lien à $_awaitingConfirmation. Ouvrez-le, puis revenez ici et '
                'connectez-vous : ${_kind == BusinessKind.services ? 'votre établissement' : 'votre boutique'} « ${_businessName.text.trim()} » sera créé${_kind == BusinessKind.services ? '' : 'e'} à ce moment-là.',
                style: muted,
              ),
              const SizedBox(height: 28),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(_awaitingConfirmation),
                child: const Text('J’ai confirmé, me connecter'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Créer ma boutique')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
            children: [
              Text('Vendez en ligne avec ELM', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(
                'Boutique : ajoutez vos produits, les clients de l’app commandent en retrait ou en '
                'livraison. Services : publiez vos prestations, suivez vos réparations et recevez '
                'des demandes de rendez-vous. Le même compte sert sur elm-app.click.',
                style: muted,
              ),
              const SizedBox(height: 24),
              BusinessKindPicker(value: _kind, onChanged: (k) => setState(() => _kind = k)),
              const SizedBox(height: 20),
              TextFormField(
                controller: _businessName,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: _kind == BusinessKind.services ? 'Nom de l’établissement' : 'Nom de la boutique',
                  hintText: _kind == BusinessKind.services ? 'Ex : Garage Diop Auto' : 'Ex : Boutique Ndèye Mode',
                ),
                validator: (v) {
                  final name = (v ?? '').trim();
                  if (name.isEmpty) return 'Donnez le nom affiché aux clients.';
                  if (name.length < 2) return 'Nom trop court : 2 caractères minimum.';
                  return null;
                },
              ),
              const SizedBox(height: 14),
              AutofillGroup(
                child: Column(
                  children: [
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.email],
                      decoration: const InputDecoration(labelText: 'Email'),
                      validator: (v) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((v ?? '').trim())
                          ? null
                          : 'Saisissez un email valide, ex. boutique@mail.com.',
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _password,
                      obscureText: _obscure,
                      textInputAction: TextInputAction.done,
                      autofillHints: const [AutofillHints.newPassword],
                      onFieldSubmitted: (_) => _busy ? null : _submit(),
                      decoration: InputDecoration(
                        labelText: 'Mot de passe',
                        helperText: '6 caractères minimum',
                        suffixIcon: IconButton(
                          tooltip: _obscure ? 'Afficher le mot de passe' : 'Masquer le mot de passe',
                          icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      validator: (v) => (v ?? '').length < 6 ? 'Mot de passe trop court : 6 caractères minimum.' : null,
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Text('Créer ma boutique'),
              ),
              const SizedBox(height: 12),
              Text(
                'En créant un compte, vous acceptez les conditions d’utilisation d’ELM '
                'et sa politique de confidentialité.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => launchUrl(Uri.parse(AppConfig.termsUrl), mode: LaunchMode.externalApplication),
                    child: const Text('Conditions'),
                  ),
                  TextButton(
                    onPressed: () => launchUrl(Uri.parse(AppConfig.privacyUrl), mode: LaunchMode.externalApplication),
                    child: const Text('Confidentialité'),
                  ),
                  TextButton(
                    onPressed: () => showContactSheet(context),
                    child: const Text('Nous contacter'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
