import 'package:flutter/material.dart';

/// Lance [task] derrière une fenêtre « [label] » avec un indicateur, impossible à
/// fermer tant qu'elle tourne (déconnexion, suppression : plusieurs appels
/// réseau, l'écran ne doit pas sembler figé). La fenêtre se ferme toujours,
/// même si [task] échoue ; l'erreur remonte à l'appelant.
Future<T> runWithBusyDialog<T>(BuildContext context, String label, Future<T> Function() task) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 20),
            Expanded(child: Text(label)),
          ],
        ),
      ),
    ),
  );
  navigator.push(route);
  try {
    return await task();
  } finally {
    // Retirée où qu'elle soit dans la pile (l'écran a pu changer entre-temps)
    if (route.isActive) navigator.removeRoute(route);
  }
}
