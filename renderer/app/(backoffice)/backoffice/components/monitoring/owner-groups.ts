import type { BusinessMonitorRow } from '@services/supabase/monitoring';
import { subscriptionStatus } from '@domain/subscription.service';

/** Un propriétaire et ses établissements : l'abonnement leur est commun. */
export interface OwnerGroup {
  owner_id:    string | null;
  owner_name:  string | null;
  owner_email: string | null;
  plan_label:  string | null;
  status:      string;
  trial_ends_at: string | null;
  expires_at:  string | null;
  businesses:  BusinessMonitorRow[];
}

export function groupByOwner(rows: BusinessMonitorRow[]): OwnerGroup[] {
  const map = new Map<string, OwnerGroup>();
  for (const row of rows) {
    const key = row.owner_id ?? row.business_id;
    if (!map.has(key)) {
      map.set(key, {
        owner_id:    row.owner_id,
        owner_name:  row.owner_name,
        owner_email: row.owner_email,
        plan_label:  row.plan_label,
        status:      row.status,
        trial_ends_at: row.trial_ends_at,
        expires_at:  row.expires_at,
        businesses:  [],
      });
    }
    map.get(key)!.businesses.push(row);
  }
  return Array.from(map.values());
}

/** Échéance de l'abonnement ; `expiringSoon` : encore valable, 7 jours au plus. */
export function groupExpiry(group: OwnerGroup) {
  const status = subscriptionStatus(group);
  const date = group.status === 'trial' ? group.trial_ends_at : group.expires_at;
  const days = date ? Math.ceil((new Date(date).getTime() - Date.now()) / 86_400_000) : null;
  return { status, date, days, expiringSoon: status !== 'expired' && days !== null && days >= 0 && days <= 7 };
}
