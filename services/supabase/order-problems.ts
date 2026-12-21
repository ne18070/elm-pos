import { supabase } from './client';
import type { ProblemAnswer, ProblemReason } from '../../domain/order-problem';

// Problèmes signalés par les clients sur leurs commandes en ligne (migration 251).

export type ProblemStatus = 'open' | 'answered' | 'solved' | 'closed';

interface ProblemBase {
  order_id:      string;
  reason:        ProblemReason;
  details:       string | null;
  status:        ProblemStatus;
  waiting_since: string;
  shop_answer:   ProblemAnswer | null;
  shop_message:  string | null;
  client_reply:  string | null;
  elm_message:   string | null;
  created_at:    string;
  /** null : commande supprimée */
  customer_name: string | null;
  total:         number | null;
}

export interface ShopProblem extends ProblemBase {
  /** Fin des 24 h laissées à la boutique */
  reply_by: string;
  /** Suivi par ELM : contesté, jamais reçu, ou sans réponse depuis 24 h */
  with_elm: boolean;
}

export interface AdminProblem extends ProblemBase {
  id:             string;
  business_id:    string;
  business_name:  string;
  currency:       string | null;
  ref:            string;
  customer_phone: string | null;
  handover_check: string | null;
  escalated_at:   string | null;
  /** Problèmes de cette boutique sur 90 jours */
  shop_recent:    number;
}

export type ProblemQueue = 'todo' | 'shop' | 'done';

/** Problèmes en cours de la boutique ; vide pour qui n'est ni propriétaire, ni admin, ni manager */
export async function getShopProblems(businessId: string): Promise<ShopProblem[]> {
  const { data, error } = await supabase.rpc('shop_order_problems', { p_business_id: businessId });
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ShopProblem[];
}

/** Dernier problème de cette commande, même clos */
export async function getOrderProblem(businessId: string, orderId: string): Promise<ShopProblem | null> {
  const { data, error } = await supabase.rpc('shop_order_problems', {
    p_business_id: businessId, p_order_id: orderId,
  });
  if (error) throw new Error(error.message);
  return ((data ?? []) as unknown as ShopProblem[])[0] ?? null;
}

export async function replyOrderProblem(orderId: string, answer: ProblemAnswer, message: string): Promise<void> {
  const { error } = await supabase.rpc('reply_order_problem', {
    p_order_id: orderId, p_answer: answer, p_message: message.trim() || undefined,
  });
  if (error) throw new Error(error.message.replace(/^ACCES_REFUSE:\s*/, ''));
}

/** Parmi ces commandes, celles dont le problème attend encore la boutique */
export async function getAwaitingProblemIds(orderIds: string[]): Promise<Set<string>> {
  const { data, error } = await supabase.rpc('order_problems_awaiting', { p_order_ids: orderIds });
  if (error) throw new Error(error.message);
  return new Set(data ?? []);
}

// ── Backoffice (superadmin) ─────────────────────────────────────────────────

export async function listAdminProblems(queue: ProblemQueue, businessId: string | null): Promise<AdminProblem[]> {
  const { data, error } = await supabase.rpc('admin_order_problems', {
    p_queue: queue, p_business: businessId ?? undefined,
  });
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as AdminProblem[];
}

export async function countAdminProblems(): Promise<number> {
  const { data, error } = await supabase.rpc('admin_order_problems_count');
  if (error) throw new Error(error.message);
  return data ?? 0;
}

/** Décision d'ELM, définitive : le client et la boutique lisent le message */
export async function closeAdminProblem(orderId: string, message: string): Promise<void> {
  const { error } = await supabase.rpc('admin_close_order_problem', { p_order_id: orderId, p_message: message });
  if (error) throw new Error(error.message);
}
