import { supabase } from './client';

// Suivi des litiges et des erreurs (backoffice, migration 210) : dossier complet
// d'une commande, d'un ordre de travail ou d'un rendez-vous, toutes boutiques.

export type CaseType = 'order' | 'service_order' | 'appointment';

export interface CaseRow {
  entity_type:     CaseType;
  entity_id:       string;
  ref:             string;
  business_id:     string;
  business_name:   string;
  currency:        string;
  client_name:     string | null;
  client_phone:    string | null;
  status:          string;
  delivery_status: string | null;
  total:           number | null;
  source:          string | null;
  created_at:      string;
}

export type ActorKind = 'member' | 'elm' | 'client' | 'server';

export interface CaseEvent {
  at:         string;
  event:      'created' | 'changed' | 'deleted' | 'payment' | 'payment_changed' | 'payment_deleted'
            | 'handover' | 'handover_wrong_code' | 'handover_location'
            | 'delivery_failed' | 'delivery_relaunched' | 'delivery_arriving'
            | 'problem_reported' | 'problem_answered' | 'problem_reopened' | 'problem_solved' | 'problem_closed' | 'refund' | 'client_notified' | 'review' | 'log' | 'note';
  actor_name: string | null;
  actor_kind: ActorKind | null;
  details:    Record<string, unknown>;
}

export interface SupportCase {
  entity_type: CaseType;
  entity_id:   string;
  created_at:  string;
  entity:      Record<string, unknown> & { ref: string; status: string };
  items:       { name: string; quantity: number; total: number }[];
  events:      CaseEvent[];
  /** id → nom des livreurs (commandes) */
  livreurs:    Record<string, string> | null;
  business: {
    id: string; name: string; phone: string | null; email: string | null; currency: string;
    owner_name: string | null; owner_email: string | null;
  };
}

export interface ActivityRow {
  id:          number;
  business_id: string;
  entity_type: CaseType;
  entity_id:   string;
  event:       CaseEvent['event'];
  details:     Record<string, unknown>;
  actor_name:  string | null;
  actor_kind:  ActorKind;
  created_at:  string;
  businesses:  { name: string; currency: string } | null;
}

export interface BusinessError {
  id:         string;
  category:   string;
  message:    string;
  url:        string | null;
  created_at: string;
  businesses: { name: string } | null;
}

export interface BusinessOption { id: string; name: string; phone: string | null }

export const ACTIVITY_PAGE_SIZE = 50;

export async function searchCases(query: string, businessId: string | null): Promise<CaseRow[]> {
  const { data, error } = await supabase.rpc('admin_support_search', {
    p_query:    query.trim() || undefined,
    p_business: businessId ?? undefined,
  });
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as CaseRow[];
}

export async function getCase(type: CaseType, id: string): Promise<SupportCase | null> {
  const { data, error } = await supabase.rpc('admin_support_case', { p_type: type, p_id: id });
  if (error) throw new Error(error.message);
  return data as unknown as SupportCase | null;
}

export async function addCaseNote(type: CaseType, id: string, text: string): Promise<void> {
  const { error } = await supabase.rpc('admin_support_note', { p_type: type, p_id: id, p_text: text });
  if (error) throw new Error(error.message);
}

/** Dernières modifications, toutes boutiques ou une seule. before : pagination par id */
export async function listActivity(businessId: string | null, before?: number): Promise<ActivityRow[]> {
  let query = supabase
    .from('support_events')
    .select('id, business_id, entity_type, entity_id, event, details, actor_name, actor_kind, created_at, businesses(name, currency)')
    .order('id', { ascending: false })
    .limit(ACTIVITY_PAGE_SIZE);
  if (businessId) query = query.eq('business_id', businessId);
  if (before)     query = query.lt('id', before);
  const { data, error } = await query;
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ActivityRow[];
}

/** Erreurs techniques rencontrées par les boutiques (gardées 7 jours, migration 039) */
export async function listBusinessErrors(businessId: string | null): Promise<BusinessError[]> {
  let query = supabase
    .from('monitoring_vitals')
    .select('id, category, message, url, created_at, businesses(name)')
    .eq('level', 'error')
    .order('created_at', { ascending: false })
    .limit(100);
  if (businessId) query = query.eq('business_id', businessId);
  const { data, error } = await query;
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as BusinessError[];
}

export async function searchBusinesses(query: string): Promise<BusinessOption[]> {
  const pattern = `%${query.trim().replace(/[\\%_]/g, '\\$&')}%`;
  const { data, error } = await supabase
    .from('businesses').select('id, name, phone').ilike('name', pattern).order('name').limit(8);
  if (error) throw new Error(error.message);
  return data ?? [];
}

export async function getBusinessOption(id: string): Promise<BusinessOption | null> {
  const { data, error } = await supabase.from('businesses').select('id, name, phone').eq('id', id).maybeSingle();
  if (error) throw new Error(error.message);
  return data;
}
