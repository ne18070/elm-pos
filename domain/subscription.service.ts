export type SubscriptionStatus = 'active' | 'trial' | 'expired';

interface SubscriptionDates {
  status: string;
  expires_at: string | null;
  trial_ends_at: string | null;
}

/** Statut réel : un abonnement « active » ou « trial » dont l'échéance est passée est expiré. */
export function subscriptionStatus(s: SubscriptionDates, now = Date.now()): SubscriptionStatus {
  const past = (iso: string | null) => !!iso && new Date(iso).getTime() < now;
  if (s.status === 'active' && past(s.expires_at)) return 'expired';
  if (s.status === 'trial' && past(s.trial_ends_at)) return 'expired';
  return s.status as SubscriptionStatus;
}

interface PlanPrice {
  price: number;
  currency: string;
  duration_days: number;
}

/** Prix d'un plan ramené au mois : un plan annuel (365 jours) compte pour 1/12 de son prix. */
export function monthlyPlanPrice(plan: Pick<PlanPrice, 'price' | 'duration_days'>): number {
  const days = plan.duration_days > 0 ? plan.duration_days : 30;
  const months = days >= 30 ? Math.round(days / 30) : days / 30;
  return Number(plan.price) / months;
}

/** Revenu mensuel récurrent, en FCFA : abonnements réellement actifs (échéance non passée) aux plans en XOF. */
export function monthlyRecurringRevenue(
  subs: (SubscriptionDates & { plans: PlanPrice | null })[],
  now = Date.now(),
): number {
  const total = subs
    .filter((s) => s.plans?.currency === 'XOF' && subscriptionStatus(s, now) === 'active')
    .reduce((acc, s) => acc + monthlyPlanPrice(s.plans!), 0);
  return Math.round(total);
}
