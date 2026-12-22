import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Ouvre [uri] dans une autre application (téléphone, WhatsApp, cartes, navigateur).
/// Renvoie false, et le dit, si aucune application ne l'a ouvert : par exemple
/// « Appeler » sur une tablette ou un iPad sans téléphonie, où rien ne se passait.
/// Une exception de la plateforme est traitée comme un échec, jamais un plantage.
Future<bool> openExternal(BuildContext context, Uri uri, {String? failureMessage}) async {
  // Avant l'attente : l'écran peut être fermé entre-temps
  final messenger = ScaffoldMessenger.of(context);
  bool opened;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    opened = false;
  }
  if (!opened) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(failureMessage ?? _defaultFailure(uri))),
      );
  }
  return opened;
}

String _defaultFailure(Uri uri) => uri.scheme == 'tel'
    ? 'Ce téléphone ne peut pas passer d’appel. Numéro : ${uri.path}'
    : 'Aucune application disponible pour ouvrir ce lien.';
