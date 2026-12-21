// Problème signalé par le client sur une commande en ligne (migration 251).

/// Motif, valeur envoyée au serveur : [apiValue].
enum OrderProblemReason {
  late('late', 'Ma commande n’arrive pas', 'Commande pas arrivée'),
  notReceived(
    'not_received',
    'Elle est indiquée remise, mais je ne l’ai pas reçue',
    'Indiquée remise, mais pas reçue',
  ),
  wrongItem('wrong_item', 'Un article est abîmé, manquant ou différent', 'Article abîmé, manquant ou différent'),
  refundMissing('refund_missing', 'Je n’ai pas été remboursé', 'Remboursement non reçu');

  const OrderProblemReason(this.apiValue, this.label, this.shopLabel);

  final String apiValue;

  /// Dit par le client
  final String label;

  /// Lu par la boutique (et rappelé au client) — mêmes textes que le web (PROBLEM_REASONS)
  final String shopLabel;

  static OrderProblemReason? parse(Object? value) {
    for (final r in values) {
      if (r.apiValue == value) return r;
    }
    return null;
  }
}

/// Réponse de la boutique
enum OrderProblemAnswer {
  resolved('resolved', 'C’est réglé', 'La boutique indique que c’est réglé'),
  redeliver('redeliver', 'Je relance la livraison', 'La boutique relance la livraison'),
  refunded('refunded', 'J’ai remboursé le client', 'La boutique indique vous avoir remboursé');

  const OrderProblemAnswer(this.apiValue, this.label, this.clientLabel);

  final String apiValue;
  final String label;
  final String clientLabel;

  static OrderProblemAnswer? parse(Object? value) {
    for (final a in values) {
      if (a.apiValue == value) return a;
    }
    return null;
  }
}

/// open : la boutique doit répondre ; answered : au client de confirmer ;
/// solved : réglé selon le client ; closed : tranché par ELM.
enum OrderProblemStatus { open, answered, solved, closed }

String? _text(Object? value) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? null : text;
}

DateTime? _date(Object? value) => value is String ? DateTime.tryParse(value)?.toLocal() : null;

class OrderProblem {
  const OrderProblem({
    required this.status,
    this.orderId,
    this.reason,
    this.details,
    this.withElm = false,
    this.replyBy,
    this.answer,
    this.shopMessage,
    this.canDispute = false,
    this.clientReply,
    this.elmMessage,
    this.createdAt,
    this.customerName,
  });

  factory OrderProblem.fromJson(Map<String, dynamic> json) => OrderProblem(
        orderId: _text(json['order_id']),
        reason: OrderProblemReason.parse(json['reason']),
        details: _text(json['details']),
        status: OrderProblemStatus.values.asNameMap()[json['status']] ?? OrderProblemStatus.closed,
        withElm: json['with_elm'] == true,
        replyBy: _date(json['reply_by']),
        answer: OrderProblemAnswer.parse(json['shop_answer']),
        shopMessage: _text(json['shop_message']),
        canDispute: json['can_dispute'] == true,
        clientReply: _text(json['client_reply']),
        elmMessage: _text(json['elm_message']),
        createdAt: _date(json['created_at']),
        customerName: _text(json['customer_name']),
      );

  /// Présent seulement dans la liste de la boutique
  final String? orderId;
  final OrderProblemReason? reason;
  final String? details;
  final OrderProblemStatus status;

  /// ELM suit le dossier : contesté, jamais reçu, ou boutique silencieuse depuis 24 h
  final bool withElm;

  /// Fin des 24 h laissées à la boutique
  final DateTime? replyBy;
  final OrderProblemAnswer? answer;
  final String? shopMessage;
  final bool canDispute;

  /// Ce que le client a écrit en contestant la réponse (boutique seulement)
  final String? clientReply;
  final String? elmMessage;
  final DateTime? createdAt;
  final String? customerName;

  bool get isActive => status == OrderProblemStatus.open || status == OrderProblemStatus.answered;

  /// La boutique doit répondre
  bool get awaitsShop => status == OrderProblemStatus.open;
}

/// Ce que l'écran d'une commande sait des problèmes (get_order_problem)
class OrderProblemState {
  const OrderProblemState({this.reasons = const [], this.problem});

  factory OrderProblemState.fromJson(Map<String, dynamic> json) => OrderProblemState(
        reasons: [
          if (json['reasons'] case final List<dynamic> list)
            for (final value in list)
              if (OrderProblemReason.parse(value) case final reason?) reason,
        ],
        problem: json['problem'] is Map
            ? OrderProblem.fromJson(Map<String, dynamic>.from(json['problem'] as Map))
            : null,
      );

  /// Motifs possibles maintenant ; vide : rien à signaler
  final List<OrderProblemReason> reasons;
  final OrderProblem? problem;

  bool get canReport => reasons.isNotEmpty;
}

/// Refus renvoyé par le serveur, à montrer tel quel
class OrderProblemException implements Exception {
  const OrderProblemException(this.message);

  final String message;

  @override
  String toString() => message;
}
