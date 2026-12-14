import { supabase } from './client';
import { q } from './q';

/** Argent à remettre par les livreurs (migrations 219, 220 et 229) */

export type LivreurPayMethod = 'cash' | 'mobile_money';

export interface LivreurCashEntry {
  id: number;
  /** encaissé · reçu par la boutique · retiré du compte sans argent reçu · déclaré hors espèces (pas dû)
   *  · frais de livraison gardés par le livreur · payé au livreur (229) */
  kind: 'collected' | 'remitted' | 'corrected' | 'declared' | 'fee' | 'paid';
  /** Mode d'un paiement au livreur */
  method?: LivreurPayMethod | null;
  amount: number;
  order_id: string | null;
  order_label: string | null;
  note: string | null;
  actor_name: string | null;
  created_at: string;
  /** Déclaré hors espèces : la boutique peut dire « c'était des espèces » (migration 220) */
  requalifiable?: boolean;
}

export interface LivreurCashBalance {
  /** Reste à remettre ; négatif : la boutique doit cet argent au livreur (229) */
  balance: number;
  /** Déclaré en mobile money ou carte ces 7 derniers jours, à vérifier */
  declared: number;
}

export interface LivreurCash {
  livreur_id: string;
  name: string;
  /** Reste à remettre ; négatif : la boutique doit cet argent au livreur (229) */
  balance: number;
  /** 60 derniers mouvements, le plus récent d'abord */
  entries: LivreurCashEntry[];
}

/** Comptes par identifiant de fiche ; livreurs actifs ou qui ont déjà encaissé. */
export async function getLivreursCashBalances(businessId: string): Promise<Record<string, LivreurCashBalance>> {
  const rows = await q<{ livreur_id: string; balance: number; declared_7d?: number }[]>(
    supabase.rpc('livreurs_cash_balances', { p_business_id: businessId }),
  );
  return Object.fromEntries((rows ?? []).map((r) => [r.livreur_id, { balance: Number(r.balance), declared: Number(r.declared_7d ?? 0) }]));
}

/** Compte d'un livreur, ou celui du livreur connecté (`livreurId` null). null : pas livreur. */
export async function getLivreurCash(businessId: string, livreurId: string | null): Promise<LivreurCash | null> {
  return q<LivreurCash | null>(
    supabase.rpc('livreur_cash_statement', { p_business_id: businessId, p_livreur_id: livreurId ?? undefined }),
  );
}

/** La boutique a reçu `amount` ; avec un motif : correction, sans argent reçu. */
export async function settleLivreurCash(cash: LivreurCash, amount: number, correctionReason?: string): Promise<void> {
  await q(supabase.rpc('settle_livreur_cash', {
    p_livreur_id: cash.livreur_id,
    p_amount: amount,
    p_balance: cash.balance,
    p_correction_reason: correctionReason,
  }));
}

/** La boutique paie au livreur ce qu'elle lui doit (solde négatif, migration 229). */
export async function payLivreur(cash: LivreurCash, amount: number, method: LivreurPayMethod): Promise<void> {
  await q(supabase.rpc('pay_livreur', {
    p_livreur_id: cash.livreur_id,
    p_amount: amount,
    p_balance: cash.balance,
    p_method: method,
  }));
}

/** Paiement déclaré hors espèces par le livreur, en réalité reçu en espèces : il le doit (responsables). */
export async function requalifyLivreurPayment(entryId: number): Promise<void> {
  await q(supabase.rpc('requalify_livreur_payment', { p_entry_id: entryId }));
}
