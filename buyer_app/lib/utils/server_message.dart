import 'package:supabase_flutter/supabase_flutter.dart';

/// Erreurs techniques (Postgres, droits, PostgREST) : jamais montrées telles quelles
final _technical = RegExp(
  r'permission denied|violates|duplicate key|null value|column |relation |function |syntax error|'
  r'invalid input|JWT|schema cache',
  caseSensitive: false,
);

/// Erreur technique ou PostgREST, pas un refus rédigé pour l'utilisateur
bool isTechnicalServerError(PostgrestException error) =>
    (error.code ?? '').startsWith('PGRST') || _technical.hasMatch(error.message);

/// Message d'un refus serveur à montrer au client. Les RPC écrivent leurs refus en
/// français pour l'utilisateur, parfois précédés d'un code (`ACCES_REFUSE: …`, retiré
/// ici) ; une erreur technique ou PostgREST (`PGRST…`) donne [fallback].
String clientServerMessage(PostgrestException error, {required String fallback}) {
  if (isTechnicalServerError(error)) return fallback;
  final message = error.message.replaceFirst(RegExp(r'^[A-Z][A-Z_]+:\s*'), '').trim();
  return message.isEmpty ? fallback : message;
}
