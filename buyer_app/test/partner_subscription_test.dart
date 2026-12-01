import 'package:elm_boutique/partner/partner_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 1, 12);

  PartnerSubscription sub(String status, {DateTime? trialEndsAt, DateTime? expiresAt}) =>
      PartnerSubscription(status: status, trialEndsAt: trialEndsAt, expiresAt: expiresAt);

  SubscriptionStatus status(PartnerSubscription? s) => PartnerSubscription.effectiveStatus(s, now);

  test('pas d’abonnement → none (bloqué)', () {
    expect(status(null), SubscriptionStatus.none);
  });

  test('essai en cours / terminé', () {
    expect(status(sub('trial', trialEndsAt: now.add(const Duration(days: 2)))), SubscriptionStatus.trial);
    expect(status(sub('trial', trialEndsAt: now.subtract(const Duration(minutes: 1)))), SubscriptionStatus.expired);
  });

  test('abonnement payé : la date dépassée l’emporte sur status = active', () {
    expect(status(sub('active', expiresAt: now.add(const Duration(days: 30)))), SubscriptionStatus.active);
    expect(status(sub('active', expiresAt: now.subtract(const Duration(days: 1)))), SubscriptionStatus.expired);
    expect(status(sub('active')), SubscriptionStatus.active);
  });

  test('statut expired ou inconnu → expired', () {
    expect(status(sub('expired', expiresAt: now.add(const Duration(days: 5)))), SubscriptionStatus.expired);
    expect(status(sub('whatever')), SubscriptionStatus.expired);
  });

  test('fromJson lit les dates ISO de Supabase', () {
    final s = PartnerSubscription.fromJson({
      'status': 'active',
      'trial_ends_at': null,
      'expires_at': '2026-12-03T12:00:00+00:00',
    });
    expect(PartnerSubscription.effectiveStatus(s, now), SubscriptionStatus.active);
    expect(s.daysRemaining(now), 2);
  });

  test('jours restants arrondis au supérieur, 0 une fois passé', () {
    expect(sub('trial', trialEndsAt: now.add(const Duration(hours: 1))).daysRemaining(now), 1);
    expect(sub('trial', trialEndsAt: now.subtract(const Duration(hours: 1))).daysRemaining(now), 0);
    expect(sub('active').daysRemaining(now), isNull);
  });
}
