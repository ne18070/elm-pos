import 'package:flutter/material.dart';

/// Retour d'un formulaire dont le bouton d'envoi est fixé en bas de l'écran.
///
/// Deux pièges, les mêmes partout :
/// - une ListView ne construit que les champs proches de l'écran : validate()
///   ignorait ceux plus bas. Ces formulaires défilent donc dans un
///   SingleChildScrollView (tous les champs construits, donc tous vérifiés) ;
/// - le champ fautif, ou le message d'erreur, pouvait être hors de vue : on fait
///   défiler jusqu'au champ ([validateAndReveal]) et le message se pose au-dessus
///   du bouton ([SubmitBar]).

/// Valide le formulaire ; s'il est refusé, fait défiler jusqu'au champ fautif le plus
/// haut à l'écran (l'ordre d'inscription des champs ne suit pas l'affichage quand des
/// champs apparaissent en cours de route). Renvoie true si tout est valide.
bool validateAndReveal(GlobalKey<FormState> formKey) {
  final form = formKey.currentState;
  if (form == null) return false;
  final invalid = form.validateGranularly();
  if (invalid.isEmpty) return true;
  BuildContext? first;
  var top = double.infinity;
  for (final field in invalid) {
    if (!field.mounted) continue;
    final box = field.context.findRenderObject();
    if (box is! RenderBox || !box.attached) continue;
    final y = box.localToGlobal(Offset.zero).dy;
    if (y < top) {
      top = y;
      first = field.context;
    }
  }
  if (first != null) {
    Scrollable.ensureVisible(
      first,
      alignment: 0.2,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }
  return false;
}

/// Zone fixée en bas de l'écran : [notice] (refus, blocage) au-dessus de [button],
/// toujours visible.
class SubmitBar extends StatelessWidget {
  const SubmitBar({super.key, required this.button, this.notice});

  final Widget button;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (notice != null) ...[
              FormNotice(notice!),
              const SizedBox(height: 8),
            ],
            button,
          ],
        ),
      ),
    );
  }
}

/// Message d'erreur d'un formulaire. Annoncé aux lecteurs d'écran dès qu'il
/// apparaît : rien d'autre ne change à l'écran.
class FormNotice extends StatelessWidget {
  const FormNotice(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        // Message long (clavier ouvert, petit écran) : il défile, le bouton reste visible
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.25),
        decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: SingleChildScrollView(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, size: 20, color: scheme.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
