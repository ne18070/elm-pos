// Problème signalé par un client sur une commande en ligne (migration 251) : motifs et
// réponses. Mêmes textes que l'app (buyer_app/lib/models/order_problem.dart).

export type ProblemReason = 'late' | 'not_received' | 'wrong_item' | 'refund_missing';
export type ProblemAnswer = 'resolved' | 'redeliver' | 'refunded';

export const PROBLEM_REASONS: Record<ProblemReason, string> = {
  late:           'Commande pas arrivée',
  not_received:   'Indiquée remise, mais pas reçue',
  wrong_item:     'Article abîmé, manquant ou différent',
  refund_missing: 'Remboursement non reçu',
};

export const PROBLEM_ANSWERS: Record<ProblemAnswer, string> = {
  resolved:  "C'est réglé",
  redeliver: 'Je relance la livraison',
  refunded:  "J'ai remboursé le client",
};
