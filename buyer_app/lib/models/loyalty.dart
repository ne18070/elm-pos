// Carte de fidélité d'une boutique liée — RPC client_app_loyalty (migration 184).

double _toDouble(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

int _toInt(Object? value) => value is num ? value.toInt() : int.tryParse('$value') ?? 0;

class LoyaltyMove {
  const LoyaltyMove({required this.type, required this.points, required this.createdAt, this.amount});

  factory LoyaltyMove.fromJson(Map<String, dynamic> json) => LoyaltyMove(
        type: '${json['type'] ?? ''}',
        points: _toInt(json['points']),
        amount: json['amount'] == null ? null : _toDouble(json['amount']),
        createdAt: DateTime.tryParse('${json['created_at']}')?.toLocal() ?? DateTime.now(),
      );

  /// earn, redeem, expire, adjust
  final String type;
  final int points;
  final double? amount;
  final DateTime createdAt;

  String get label => switch (type) {
        'earn' => 'Points gagnés',
        'redeem' => 'Points utilisés',
        'expire' => 'Points expirés',
        // Commande ou travail annulé (migration 225), ou annulation levée
        'adjust' => points > 0 ? 'Points rendus' : 'Points repris',
        _ => 'Ajustement',
      };
}

class LoyaltyCard {
  const LoyaltyCard({
    required this.businessId,
    required this.businessName,
    required this.balance,
    required this.totalEarned,
    required this.earnPer,
    required this.pointValue,
    required this.minRedeem,
    this.logoUrl,
    this.currency = 'XOF',
    this.nextExpiry,
    this.recent = const [],
  });

  factory LoyaltyCard.fromJson(Map<String, dynamic> json) => LoyaltyCard(
        businessId: '${json['business_id']}',
        businessName: '${json['business_name'] ?? ''}',
        logoUrl: json['logo_url'] as String?,
        currency: (json['currency'] as String?) ?? 'XOF',
        balance: _toInt(json['balance']),
        totalEarned: _toInt(json['total_earned']),
        nextExpiry: DateTime.tryParse('${json['next_expiry'] ?? ''}'),
        earnPer: _toInt(json['earn_per']).clamp(1, 1 << 31),
        pointValue: _toInt(json['point_value']),
        minRedeem: _toInt(json['min_redeem']),
        recent: ((json['recent'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => LoyaltyMove.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  final String businessId;
  final String businessName;
  final String? logoUrl;
  final String currency;
  final int balance;
  final int totalEarned;
  final DateTime? nextExpiry;

  /// 1 point par [earnPer] dépensés ; 1 point vaut [pointValue] à l'utilisation
  final int earnPer;
  final int pointValue;

  /// Points nécessaires avant de pouvoir les utiliser
  final int minRedeem;
  final List<LoyaltyMove> recent;

  /// Valeur du solde en argent
  double get value => (balance * pointValue).toDouble();

  bool get canRedeem => balance >= minRedeem;
  int get missingPoints => canRedeem ? 0 : minRedeem - balance;

  /// Progression vers le seuil d'utilisation (0 → 1)
  double get progress => minRedeem <= 0 ? 1 : (balance / minRedeem).clamp(0, 1).toDouble();

  /// Dépense encore nécessaire pour atteindre le seuil
  double get spendToRedeem => (missingPoints * earnPer).toDouble();
}
