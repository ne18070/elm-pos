import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/crash_reporting.dart';
import '../utils/format.dart';
import 'partner_repository.dart';

/// Formulaire modifié et pas enregistré : le retour (bouton, geste, flèche de la
/// barre) demande « Quitter sans enregistrer ? ». Une sortie par Navigator.pop
/// (après l'enregistrement) n'est pas retenue. [isDirty] compare les champs à
/// leurs valeurs d'ouverture.
///
/// canPop toujours faux : les champs (distances de livraison ajoutées à la volée…)
/// ne préviennent pas tous d'un changement, la vérification se fait au retour.
class UnsavedChangesScope extends StatelessWidget {
  const UnsavedChangesScope({super.key, required this.isDirty, required this.child});

  final bool Function() isDirty;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final navigator = Navigator.of(context);
          if (!isDirty() || await confirmDiscardChanges(context)) navigator.pop();
        },
        child: child,
      );
}

/// « Quitter sans enregistrer ? » : vrai si l'utilisateur abandonne ses modifications
Future<bool> confirmDiscardChanges(BuildContext context) async {
  final leave = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Quitter sans enregistrer ?'),
      content: const Text('Vos modifications seront perdues.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Continuer')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
          child: const Text('Quitter'),
        ),
      ],
    ),
  );
  return leave == true;
}

/// Message lisible pour une erreur d'action partenaire (RPC, RLS, réseau).
String partnerErrorMessage(Object error) {
  if (error is PartnerException) return error.message;
  if (error is PartnerActionError) return error.message;
  if (error is PostgrestException) {
    // Rattachement par code livreur (migration 231)
    const linkErrors = {
      'DEJA_MEMBRE': 'Vous faites déjà partie de l’équipe de cette boutique.',
      'DEMANDE_INTROUVABLE': 'Cette demande n’existe plus.',
      'DEMANDE_EXPIREE': 'Cette demande a expiré ou a déjà été traitée.',
      'LIVREUR_CLIENT_PAS_PRET': 'Le livreur choisi par le client n’a pas encore levé la main.',
      'ENCAISSER_AVANT_LIVREUR_CLIENT': 'Encaissez la commande avant de la confier au livreur du client.',
    };
    for (final entry in linkErrors.entries) {
      if (error.message.contains(entry.key)) return entry.value;
    }
    final message = error.message.replaceFirst(
        RegExp(
            r'^(ACCES_REFUSE|MONTANT_SUPERIEUR_AU_RESTE|ENCAISSER_AVANT_LIVRAISON|LIMITE_LIVRAISONS|COMMANDE_DEJA_PRISE|COMMANDE_PLUS_DISPONIBLE|NUMERO_TROP_COURT|DEPENSE_INVALIDE|DEPENSE_INTROUVABLE|PERIODE_INVALIDE):\s*'),
        '');
    return message.isEmpty ? 'Action refusée.' : message;
  }
  // Erreur inattendue (ni refus serveur, ni réseau) : remontée pour être corrigée
  if (!_isNetworkError(error)) {
    CrashReporting.record(error, StackTrace.current, reason: 'Erreur partenaire inattendue');
  }
  return 'Connexion impossible. Vérifiez le réseau et réessayez.';
}

/// Coupure réseau attendue (hors ligne, DNS, délai) : pas un bug, pas de rapport
bool _isNetworkError(Object error) {
  final text = '$error';
  return error is TimeoutException ||
      error is AuthRetryableFetchException ||
      text.contains('SocketException') ||
      text.contains('ClientException') ||
      text.contains('HandshakeException') ||
      text.contains('Failed host lookup') ||
      text.contains('Connection');
}

void showPartnerToast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Renvoie false (et le dit) si aucune application n'a ouvert le lien
Future<bool> openExternal(BuildContext context, Uri uri) async {
  final messenger = ScaffoldMessenger.of(context);
  bool opened;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    opened = false;
  }
  if (!opened) {
    messenger.showSnackBar(const SnackBar(content: Text('Aucune application disponible pour ouvrir ce lien.')));
  }
  return opened;
}

/// Pastille de statut (couleurs du thème : lisible en clair comme en sombre).
enum StatusTone { neutral, info, warning, success, danger }

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.label, this.tone = StatusTone.neutral});

  final String label;
  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg) = switch (tone) {
      StatusTone.neutral => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
      StatusTone.info => (scheme.primaryContainer, scheme.onPrimaryContainer),
      StatusTone.warning => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      StatusTone.success => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      StatusTone.danger => (scheme.errorContainer, scheme.onErrorContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Client avec appel et WhatsApp à portée de pouce.
class CustomerContactCard extends StatelessWidget {
  const CustomerContactCard({super.key, required this.name, required this.phone, this.phone2, this.extra});

  final String? name;
  final String? phone;

  /// Autre numéro à appeler si le premier ne répond pas
  final String? phone2;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final digits = digitsOnly(phone ?? '');
    final hasPhone = digits.length >= 7;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Client', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            Text(
              (name ?? '').trim().isEmpty ? 'Client sans nom' : name!.trim(),
              style: theme.textTheme.titleMedium,
            ),
            if (hasPhone) Text(phone!.trim(), style: theme.textTheme.bodyMedium),
            if (extra != null) ...[const SizedBox(height: 6), extra!],
            if (hasPhone) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => openExternal(context, Uri(scheme: 'tel', path: phone!.trim())),
                      icon: const Icon(Icons.call_outlined),
                      label: const Text('Appeler'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => openExternal(context, Uri.parse('https://wa.me/${whatsAppNumber(phone!)}')),
                      icon: const Icon(Icons.chat_outlined),
                      label: const Text('WhatsApp'),
                    ),
                  ),
                ],
              ),
            ],
            if (digitsOnly(phone2 ?? '').length >= 7) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => openExternal(context, Uri(scheme: 'tel', path: phone2!.replaceAll(' ', ''))),
                  icon: const Icon(Icons.call_outlined),
                  label: Text('2ᵉ numéro : $phone2'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Liste vide ou filtrée sans résultat : dit pourquoi.
class PartnerEmptyState extends StatelessWidget {
  const PartnerEmptyState({super.key, required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 48),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}
