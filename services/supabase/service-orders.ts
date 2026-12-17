import { supabase } from './client';
import { syncServiceOrdersAccounting } from './accounting';
import { logAction } from './logger';
import { getLoyaltyConfig, earnPoints } from './loyalty';

type ServiceOrderActor = { userId?: string; userName?: string; role?: string };

// ── Types ────────────────────────────────────────────────────────────────────

export type ServiceOrderStatus = 'attente' | 'en_cours' | 'pause' | 'termine' | 'paye' | 'annule';

export interface ServiceOrderPayment {
  id:          string;
  order_id:    string;
  business_id: string;
  amount:      number;
  method:      string;
  paid_at:     string;
}

export interface ServiceCategory {
  id:          string;
  business_id: string;
  name:        string;
  color:       string;
  sort_order:  number;
}

// Types de sujets — libres, exemples courants fournis mais non limitatifs
export type SubjectType = 'vehicule' | 'appareil' | 'billet' | 'client' | 'autre';

export interface ServiceCatalogItem {
  id:           string;
  business_id:  string;
  name:         string;
  description?: string | null;
  category_id:  string | null;
  category?:    string; // champ texte legacy
  service_category?: { id: string; name: string; color?: string } | null;
  price:        number;
  duration_min: number | null;
  is_active:    boolean;
  sort_order:   number;
}

// Sujet de service générique (véhicule, appareil électronique, billet, client…)
export interface ServiceSubject {
  id:          string;
  business_id: string;
  client_id?:  string | null;
  reference:   string;              // identifiant principal (plaque, n° série, nom, n° billet…)
  type_sujet:  SubjectType;
  designation?: string | null;      // description libre (Toyota Corolla / iPhone 12 / DKR→CDG)
  notes?:      string | null;
  created_at:  string;
}

export interface ServiceOrderItem {
  id:         string;
  order_id:   string;
  service_id: string | null;
  name:       string;
  price:      number;
  quantity:   number;
  total:      number;
}

export interface ServiceOrder {
  id:              string;
  business_id:     string;
  order_number:    number;
  subject_id?:     string | null;
  subject_ref?:    string | null;
  subject_type?:   string | null;
  subject_info?:   string | null;
  client_name?:    string | null;
  client_phone?:   string | null;
  assigned_to?:    string | null;   // staff.id
  assigned_name?:  string | null;   // dénormalisé pour affichage rapide
  status:          ServiceOrderStatus;
  total:           number;
  paid_amount:     number;
  payment_method?: string | null;
  notes?:          string | null;
  started_at?:      string | null;
  finished_at?:     string | null;
  paid_at?:         string | null;
  created_at:       string;
  client_rating?:   number | null;
  client_feedback?: string | null;
  delay_note?:      string | null;
  is_credit?:       boolean | null;
  items?:           ServiceOrderItem[];
  payments?:        ServiceOrderPayment[];
}

export interface TechnicianServiceOrderItem {
  id: string;
  name: string;
  quantity: number;
}

export interface TechnicianServiceOrder {
  id: string;
  order_number: number;
  status: ServiceOrderStatus;
  subject_ref: string | null;
  subject_type: string | null;
  subject_info: string | null;
  client_name: string | null;
  notes: string | null;
  created_at: string;
  started_at?: string | null;
  finished_at?: string | null;
  items: TechnicianServiceOrderItem[];
}

export interface TechnicianWorkspaceData {
  business: { name: string; logo_url: string | null };
  technician: { id: string; name: string };
  orders: TechnicianServiceOrder[];
}

// ── Catalogue ────────────────────────────────────────────────────────────────

export async function getServiceCategories(businessId: string): Promise<ServiceCategory[]> {
  const { data, error } = await supabase
    .from('service_categories')
    .select('*')
    .eq('business_id', businessId)
    .order('sort_order')
    .order('name');
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceCategory[];
}

export async function upsertServiceCategory(
  businessId: string,
  input: { id?: string; name: string; color?: string; sort_order?: number }
): Promise<ServiceCategory> {
  const payload: any = {
    business_id: businessId,
    name:        input.name.trim(),
    color:       input.color || 'bg-slate-500/20 text-slate-300',
    sort_order:  input.sort_order ?? 0,
  };
  if (input.id) payload.id = input.id;
  const { data, error } = await supabase.from('service_categories').upsert(payload).select().single();
  if (error) throw new Error(error.message);
  return data as unknown as ServiceCategory;
}

export async function deleteServiceCategory(id: string): Promise<void> {
  const { error } = await supabase.from('service_categories').delete().eq('id', id);
  if (error) throw new Error(error.message);
}

export async function getServiceCatalog(businessId: string): Promise<ServiceCatalogItem[]> {
  const { data, error } = await supabase
    .from('service_catalog')
    .select('*')
    .eq('business_id', businessId)
    .eq('is_active', true)
    .order('sort_order')
    .order('name');
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceCatalogItem[];
}

export async function getAllServiceCatalog(businessId: string): Promise<ServiceCatalogItem[]> {
  const { data, error } = await supabase
    .from('service_catalog')
    .select('*, service_category:service_categories(id, name, color)')
    .eq('business_id', businessId)
    .order('sort_order')
    .order('name');
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceCatalogItem[];
}

export async function upsertServiceCatalogItem(
  businessId: string,
  input: { id?: string; name: string; description?: string | null; category_id: string | null; price: number; duration_min?: number | null; sort_order?: number }
): Promise<ServiceCatalogItem> {
  const payload: any = {
    business_id:  businessId,
    name:         input.name.trim(),
    description:  input.description?.trim() || null,
    category_id:  input.category_id,
    price:        input.price,
    duration_min: input.duration_min ?? null,
    sort_order:   input.sort_order ?? 0,
    is_active:    true,
  };
  if (input.id) payload.id = input.id;
  const { data, error } = await supabase.from('service_catalog').upsert(payload, { onConflict: 'id' }).select().single();
  if (error) throw new Error(error.message);
  return data;
}

export async function toggleServiceCatalogItem(id: string, isActive: boolean): Promise<void> {
  const { error } = await supabase.from('service_catalog').update({ is_active: isActive }).eq('id', id);
  if (error) throw new Error(error.message);
}

export async function deleteServiceCatalogItem(id: string): Promise<void> {
  const { error } = await supabase.from('service_catalog').delete().eq('id', id);
  if (error) throw new Error(error.message);
}

// ── Résumé léger de tous les ordres (pour historique) ────────────────────────

export interface ServiceOrderSummary {
  id:           string;
  order_number: number;
  subject_id:   string | null;
  subject_ref:  string | null;
  subject_type: string | null;
  subject_info: string | null;
  client_name:  string | null;
  client_phone: string | null;
  status:       ServiceOrderStatus;
  total:        number;
  paid_amount:  number;
  created_at:   string;
}

export async function getOrdersSummary(businessId: string): Promise<ServiceOrderSummary[]> {
  const { data, error } = await supabase
    .from('service_orders')
    .select('id, order_number, subject_id, subject_ref, subject_type, subject_info, client_name, client_phone, status, total, paid_amount, created_at')
    .eq('business_id', businessId)
    .order('created_at', { ascending: false })
    .limit(500);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceOrderSummary[];
}

export async function getOrdersByClientName(businessId: string, clientName: string): Promise<ServiceOrder[]> {
  const { data, error } = await supabase
    .from('service_orders')
    .select('*, items:service_order_items(*), payments:service_order_payments(id, amount, method, paid_at)')
    .eq('business_id', businessId)
    .eq('client_name', clientName)
    .order('created_at', { ascending: false })
    .limit(50);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceOrder[];
}

// ── Sujets de service ────────────────────────────────────────────────────────

export async function searchSubjects(businessId: string, ref: string): Promise<ServiceSubject[]> {
  const { data, error } = await supabase
    .from('service_subjects')
    .select('*')
    .eq('business_id', businessId)
    .ilike('reference', `%${ref}%`)
    .order('created_at', { ascending: false })
    .limit(10);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceSubject[];
}

export async function getClientVisitStats(
  businessId: string,
  clientNames: string[]
): Promise<Map<string, { count: number; lastVisit: string | null }>> {
  if (!clientNames.length) return new Map();
  const { data } = await supabase
    .from('service_orders')
    .select('client_name, created_at')
    .eq('business_id', businessId)
    .in('client_name', clientNames)
    .order('created_at', { ascending: false });

  const stats = new Map<string, { count: number; lastVisit: string | null }>();
  for (const o of (data ?? []) as { client_name: string; created_at: string }[]) {
    const key = o.client_name?.toLowerCase().trim();
    if (!key) continue;
    const s = stats.get(key) ?? { count: 0, lastVisit: null };
    s.count++;
    if (!s.lastVisit) s.lastVisit = o.created_at;
    stats.set(key, s);
  }
  return stats;
}

export async function getSubjectHistory(businessId: string, subjectId: string): Promise<ServiceOrder[]> {
  const { data, error } = await supabase
    .from('service_orders')
    .select('*, items:service_order_items(*), payments:service_order_payments(id, amount, method, paid_at)')
    .eq('business_id', businessId)
    .eq('subject_id', subjectId)
    .order('created_at', { ascending: false })
    .limit(20);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceOrder[];
}

export async function getSubjects(businessId: string): Promise<ServiceSubject[]> {
  const { data, error } = await supabase
    .from('service_subjects')
    .select('*')
    .eq('business_id', businessId)
    .order('created_at', { ascending: false })
    .limit(200);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ServiceSubject[];
}

async function upsertSubject(
  businessId: string,
  input: { reference: string; type_sujet: SubjectType; designation?: string }
): Promise<ServiceSubject> {
  const { data: existing } = await supabase
    .from('service_subjects')
    .select('id')
    .eq('business_id', businessId)
    .eq('reference', input.reference.trim())
    .maybeSingle();

  const payload: any = {
    business_id:  businessId,
    reference:    input.reference.trim(),
    type_sujet:   input.type_sujet,
    designation:  input.designation?.trim() || null,
  };
  if (existing?.id) payload.id = existing.id;

  const { data, error } = await supabase
    .from('service_subjects')
    .upsert(payload, { onConflict: 'id' })
    .select()
    .single();
  if (error) throw new Error(error.message);
  return data as unknown as ServiceSubject;
}

// ── Ordres de travail ────────────────────────────────────────────────────────

export async function getServiceOrders(
  businessId: string,
  opts?: {
    date?: string; status?: ServiceOrderStatus | 'all';
    /** Plusieurs statuts à la fois (tableau de l'atelier) — prioritaire sur `status`. */
    statuses?: ServiceOrderStatus[];
    search?: string; page?: number; pageSize?: number;
  }
): Promise<{ data: ServiceOrder[]; count: number }> {
  const page = Math.max(1, opts?.page ?? 1);
  const pageSize = Math.max(1, opts?.pageSize ?? 25);
  const from = (page - 1) * pageSize;
  const to = from + pageSize - 1;
  let q = supabase
    .from('service_orders')
    .select('*, items:service_order_items(id, name, quantity)', { count: 'exact' })
    .eq('business_id', businessId)
    .order('created_at', { ascending: false })
    .range(from, to);

  if (opts?.statuses?.length) {
    q = q.in('status', opts.statuses);
  } else if (opts?.status && opts.status !== 'all') {
    q = q.eq('status', opts.status);
  }
  if (opts?.date) {
    q = q.gte('created_at', `${opts.date}T00:00:00Z`).lte('created_at', `${opts.date}T23:59:59Z`);
  }
  if (opts?.search?.trim()) {
    const term = opts.search.trim().replace(/[%_,]/g, ' ');
    q = q.or(`subject_ref.ilike.%${term}%,subject_info.ilike.%${term}%,client_name.ilike.%${term}%,client_phone.ilike.%${term}%`);
  }

  const { data, error, count } = await q;
  if (error) throw new Error(error.message);
  return { data: (data ?? []) as unknown as ServiceOrder[], count: count ?? 0 };
}

export interface ServiceOrderClient {
  name:        string;
  phone:       string;
  lastRef:     string;
  lastService: string;
  lastStatus:  string;
  lastTotal:   number;
}

/** Retourne la liste dédupliquée des clients ayant au moins un OT, avec leur dernier OT. */
export async function getDistinctServiceClients(businessId: string): Promise<ServiceOrderClient[]> {
  const { data, error } = await supabase
    .from('service_orders')
    .select('client_name, client_phone, order_number, status, total, items:service_order_items(name)')
    .eq('business_id', businessId)
    .not('client_phone', 'is', null)
    .not('client_name', 'is', null)
    .order('created_at', { ascending: false })
    .limit(500);
  if (error || !data) return [];
  const seen = new Map<string, ServiceOrderClient>();
  for (const row of data) {
    if (!row.client_phone || seen.has(row.client_phone)) continue;
    seen.set(row.client_phone, {
      name:        row.client_name ?? '',
      phone:       row.client_phone,
      lastRef:     `OT-${String(row.order_number).padStart(4, '0')}`,
      lastService: (row.items as { name: string }[])?.[0]?.name ?? '',
      lastStatus:  row.status,
      lastTotal:   row.total ?? 0,
    });
  }
  return Array.from(seen.values());
}

/** Retourne le nombre d'OT "termine" non encore encaissés (hors crédits accordés). */
export async function getUnpaidTerminatedCount(businessId: string): Promise<number> {
  const { count, error } = await supabase
    .from('service_orders')
    .select('id', { count: 'exact', head: true })
    .eq('business_id', businessId)
    .eq('status', 'termine')
    .eq('is_credit' as any, false);
  if (error) return 0;
  return count ?? 0;
}

/** Bascule le flag crédit d'un OT. */
export async function toggleServiceOrderCredit(id: string, isCredit: boolean): Promise<void> {
  const { error } = await supabase
    .from('service_orders')
    .update({ is_credit: isCredit } as any)
    .eq('id', id);
  if (error) throw new Error(error.message);
}

/** Sauvegarde la note explicative du retard d'encaissement sur un OT. */
export async function saveDelayNote(id: string, note: string): Promise<void> {
  const { error } = await supabase
    .from('service_orders')
    .update({ delay_note: note.trim() || null } as any)
    .eq('id', id);
  if (error) throw new Error(error.message);
}

/** Retourne le nombre d'OT "en_cours" démarrés avant il y a `days` jours calendaires. */
export async function getStaleOrderCount(businessId: string, days = 3): Promise<number> {
  // Comparer par jour calendaire UTC : seuil=1 → tout OT démarré avant aujourd'hui (minuit UTC)
  const cutoff = new Date();
  cutoff.setUTCHours(0, 0, 0, 0);
  cutoff.setUTCDate(cutoff.getUTCDate() - (days - 1));
  const { count, error } = await supabase
    .from('service_orders')
    .select('id', { count: 'exact', head: true })
    .eq('business_id', businessId)
    .eq('status', 'en_cours')
    .not('started_at', 'is', null)
    .lt('started_at', cutoff.toISOString());
  if (error) return 0;
  return count ?? 0;
}

export async function getServiceOrderById(id: string): Promise<ServiceOrder | null> {
  const { data, error } = await supabase
    .from('service_orders')
    .select('*, items:service_order_items(*), payments:service_order_payments(id, amount, method, paid_at)')
    .eq('id', id)
    .maybeSingle();
  if (error) throw new Error(error.message);
  return (data ?? null) as unknown as ServiceOrder | null;
}

export async function getServiceOrderCounts(
  businessId: string,
  opts?: { date?: string; search?: string }
): Promise<Record<ServiceOrderStatus | 'all', number>> {
  const { data, error } = await supabase.rpc('get_service_order_counts', {
    p_business_id: businessId,
    p_date:        opts?.date   || undefined,
    p_search:      opts?.search?.trim().replace(/[%_,]/g, ' ') || undefined,
  });
  if (error) throw new Error(error.message);

  const raw = (data ?? {}) as Partial<Record<ServiceOrderStatus, number>>;
  const all = (Object.values(raw) as number[]).reduce((s, n) => s + n, 0);
  return {
    all,
    attente:  raw.attente  ?? 0,
    en_cours: raw.en_cours ?? 0,
    pause:    raw.pause    ?? 0,
    termine:  raw.termine  ?? 0,
    paye:     raw.paye     ?? 0,
    annule:   raw.annule   ?? 0,
  };
}

export interface CreateServiceOrderInput {
  businessId:    string;
  subjectRef?:   string;
  subjectType?:  SubjectType;
  subjectInfo?:  string;
  clientName?:   string;
  clientPhone?:  string;
  assignedTo?:   string;   // staff.id
  assignedName?: string;   // staff.name (dénormalisé)
  notes?:        string;
  createdBy?:    string;
  createdByName?: string;
  items: Array<{ service_id?: string | null; name: string; price: number; quantity: number }>;
}

export async function createServiceOrder(input: CreateServiceOrderInput): Promise<ServiceOrder> {
  // La fiche client est créée par le serveur si le numéro est nouveau
  // (trg_service_orders_feed_clients, migration 234)
  let subjectId: string | null = null;
  if (input.subjectRef?.trim()) {
    const subject = await upsertSubject(input.businessId, {
      reference:   input.subjectRef,
      type_sujet:  input.subjectType ?? 'autre',
      designation: input.subjectInfo,
    });
    subjectId = subject.id;
  }

  const total = input.items.reduce((s, i) => s + i.price * i.quantity, 0);

  const { data: order, error: orderErr } = await supabase
    .from('service_orders')
    .insert({
      business_id:   input.businessId,
      subject_id:    subjectId,
      subject_ref:   input.subjectRef?.trim() || null,
      subject_type:  input.subjectType ?? null,
      subject_info:  input.subjectInfo?.trim() || null,
      client_name:   input.clientName?.trim() || null,
      client_phone:  input.clientPhone?.trim() || null,
      assigned_to:   input.assignedTo ?? null,
      assigned_name: input.assignedName ?? null,
      notes:         input.notes?.trim() || null,
      created_by:    input.createdBy ?? null,
      total,
      paid_amount:   0,
      status:        'attente',
    } as unknown as import('./database.types').TablesInsert<'service_orders'>)
    .select()
    .single();
  if (orderErr) throw new Error(orderErr.message);

  if (input.items.length > 0) {
    const { error: itemErr } = await supabase.from('service_order_items').insert(
      input.items.map(i => ({
        order_id:   order.id,
        service_id: i.service_id ?? null,
        name:       i.name,
        price:      i.price,
        quantity:   i.quantity,
        total:      i.price * i.quantity,
      }))
    );
    if (itemErr) throw new Error(itemErr.message);
  }

  logAction({
    business_id: input.businessId,
    action:      'service_order.created',
    entity_type: 'service_order',
    entity_id:   order.id,
    user_id:     input.createdBy,
    user_name:   input.createdByName,
    metadata: {
      order_number: order.order_number,
      total,
      items_count: input.items.length,
      subject_ref: input.subjectRef ?? null,
      client_name: input.clientName ?? null,
    },
  });

  return {
    ...order,
    items: input.items.map((i, idx) => ({
      id: idx + '', order_id: order.id, service_id: i.service_id ?? null,
      name: i.name, price: i.price, quantity: i.quantity, total: i.price * i.quantity,
    })),
  } as unknown as ServiceOrder;
}

/** Le travail a changé depuis que l'écran l'a chargé : rien n'est enregistré, l'écran doit le relire. */
export class ServiceOrderChangedError extends Error {}

export async function updateServiceOrderStatus(
  id: string,
  status: ServiceOrderStatus,
  actor?: ServiceOrderActor
): Promise<void> {
  // Timestamps (started_at, finished_at, paid_at) are set by the DB trigger
  // trg_service_order_status_timestamps using NOW() — never use new Date() here
  // because the client clock can be wrong (wrong system time, etc.)
  const updates: any = { status };
  const { data: order, error } = await supabase
    .from('service_orders')
    .update(updates)
    .eq('id', id)
    .select('id, business_id, order_number, status')
    .single();
  // Déjà payé ou annulé ailleurs (migration 227)
  if (error?.hint === 'service_order_closed') throw new ServiceOrderChangedError(error.message);
  if (error) throw new Error(error.message);

  if (order) {
    logAction({
      business_id: order.business_id,
      action:      'service_order.status_updated',
      entity_type: 'service_order',
      entity_id:   id,
      user_id:     actor?.userId,
      user_name:   actor?.userName,
      metadata:    { order_number: order.order_number, status },
    });
  }
}

export async function getOrCreateServiceTechnicianToken(
  businessId: string,
  serviceOrderId: string,
  staffId: string,
): Promise<string> {
  const { data, error } = await supabase.rpc('get_or_create_service_technician_token', {
    p_business_id: businessId,
    p_service_order_id: serviceOrderId,
    p_staff_id: staffId,
  });
  if (error) throw new Error(error.message);
  return data;
}

export async function getTechnicianServiceOrders(token: string): Promise<TechnicianWorkspaceData> {
  const { data, error } = await supabase.rpc('get_technician_service_orders', { p_token: token });
  if (error) throw new Error(error.message);
  const result = data as unknown as (TechnicianWorkspaceData & { error?: string }) | null;
  if (!result || result.error) {
    throw new Error(result?.error === 'expired_token' ? 'Lien expiré' : 'Lien invalide');
  }
  return result;
}

/**
 * Cet OT partira-t-il en push vers une app ELM Boutique liée au comptoir
 * (migration 178) ? Mêmes règles que l'envoi : numéro lié, ordre couvert par la
 * liaison, pas retiré de « Mes suivis » par le client. null si on ne sait pas
 * (erreur) : l'appelant n'affiche alors rien plutôt qu'un état faux.
 */
export async function hasClientApp(serviceOrderId: string): Promise<boolean | null> {
  const { data, error } = await supabase.rpc('has_client_app', { p_service_order_id: serviceOrderId });
  return error ? null : data === true;
}

/**
 * Un lien de suivi valide existe-t-il pour cet OT (envoyé par WhatsApp/SMS ou
 * créé par une demande publique) ? Les jetons créés automatiquement pour une app
 * liée (auto_created) ne comptent pas : ils n'ont jamais été envoyés au client.
 * null en cas d'erreur.
 */
export async function hasTrackingLink(serviceOrderId: string): Promise<boolean | null> {
  const { count, error } = await supabase
    .from('client_tracking_tokens')
    .select('token', { count: 'exact', head: true })
    .eq('service_order_id', serviceOrderId)
    .eq('auto_created', false)
    .gt('expires_at', new Date().toISOString());
  return error ? null : (count ?? 0) > 0;
}

/**
 * Notifie le client (Web Push + app ELM Boutique) du statut actuel de l'OT.
 * Fire-and-forget : n'échoue jamais. Le serveur exige d'être membre de
 * l'établissement (session) ou technicien assigné (technicianToken).
 */
export async function notifyServiceOrderClient(serviceOrderId: string, technicianToken?: string): Promise<void> {
  try {
    const { data: { session } } = await supabase.auth.getSession();
    await fetch('/api/client-push/notify', {
      method:  'POST',
      headers: {
        'Content-Type': 'application/json',
        ...(session?.access_token ? { Authorization: `Bearer ${session.access_token}` } : {}),
      },
      body: JSON.stringify({ serviceOrderId, technicianToken }),
    });
  } catch { /* notification best-effort */ }
}

export async function updateTechnicianServiceOrderStatus(
  token: string,
  orderId: string,
  status: Extract<ServiceOrderStatus, 'en_cours' | 'pause' | 'termine'>,
): Promise<void> {
  const { data, error } = await supabase.rpc('update_technician_service_order_status', {
    p_token: token,
    p_order_id: orderId,
    p_status: status,
  });
  if (error) throw new Error(error.message);
  const res = data as unknown as { success?: boolean; error?: string } | null;
  if (!res?.success) {
    const code = res?.error;
    if (code === 'invalid_transition') throw new Error('Transition non autorisée');
    if (code === 'closed_order') throw new Error("Ce travail n'est plus modifiable");
    if (code === 'not_assigned') throw new Error("Ce travail n'est plus assigné à ce technicien");
    throw new Error(code === 'expired_token' ? 'Lien expiré' : 'Action refusée');
  }
}

export async function payServiceOrder(
  id: string,
  amount: number,
  paymentMethod: string,
  actor?: ServiceOrderActor,
  /** Points de fidélité utilisés en plus de `amount` (0 : tout est réglé en points) */
  loyaltyPoints = 0,
): Promise<{ isFullyPaid: boolean; loyaltyError?: string }> {
  // Atomic: lock row + update order + insert payment(s) in one DB transaction
  const payment = { p_id: id, p_amount: amount, p_method: paymentMethod };
  const { data, error } = loyaltyPoints > 0
    ? await supabase.rpc('pay_service_order_with_points', { ...payment, p_points: loyaltyPoints })
    : await supabase.rpc('pay_service_order', payment);
  if (error) throw new Error(error.message);

  const result = data as {
    id: string; business_id: string; order_number: number;
    total: number; new_paid_amount: number; is_fully_paid: boolean;
    client_name: string | null; client_phone: string | null;
  };

  // Side-effects run after the transaction commits — failures don't affect payment
  // Accounting sync: fire-and-forget (un acompte a sa propre écriture)
  syncServiceOrdersAccounting(result.business_id).catch(e =>
    console.warn('[service-orders] accounting sync failed', e)
  );

  let loyaltyError: string | undefined;
  if (result.is_fully_paid) {
    // Loyalty: surface the error to the caller instead of swallowing it
    if (result.client_name) {
      try {
        const cfg = await getLoyaltyConfig(result.business_id);
        await earnPoints(result.business_id, result.client_name, result.client_phone ?? null, result.total, cfg, id);
      } catch (e: any) {
        loyaltyError = e?.message ?? 'Erreur attribution points';
      }
    }
  }

  logAction({
    business_id: result.business_id,
    action:      result.is_fully_paid ? 'service_order.paid' : 'service_order.acompte',
    entity_type: 'service_order',
    entity_id:   id,
    user_id:     actor?.userId,
    user_name:   actor?.userName,
    metadata: {
      order_number:   result.order_number,
      amount,
      payment_method: paymentMethod,
      ...(loyaltyPoints > 0 ? { loyalty_points: loyaltyPoints } : {}),
      total:          result.total,
      paid_amount:    result.new_paid_amount,
      client_name:    result.client_name ?? null,
    },
  });

  return { isFullyPaid: result.is_fully_paid, loyaltyError };
}

export async function updateServiceOrder(
  id: string,
  input: {
    subjectRef?:  string; subjectType?: string; subjectInfo?: string;
    clientName?:  string; clientPhone?: string;
    assignedTo?:  string | null; assignedName?: string | null;
    notes?: string;
    items?: Array<{ service_id?: string | null; name: string; price: number; quantity: number }>;
    /** Total montré à l'écran : les lignes ne remplacent pas celles changées ailleurs entre-temps */
    seenTotal?: number;
  },
  actor?: ServiceOrderActor
): Promise<void> {
  const { data: before, error: beforeErr } = await supabase
    .from('service_orders')
    .select('id, business_id, order_number, status, total, paid_amount, payment_method, subject_ref, subject_type, subject_info, client_name, client_phone, notes')
    .eq('id', id)
    .single();
  if (beforeErr) throw new Error(beforeErr.message);

  if (before?.status === 'paye' && actor?.role !== 'owner') {
    throw new Error('Seul le proprietaire peut modifier une facture payee');
  }

  let previousItems: Array<{ service_id: string | null; name: string; price: number; quantity: number; total: number }> = [];
  if (input.items !== undefined) {
    const { data: itemsData, error: itemsErr } = await supabase
      .from('service_order_items')
      .select('service_id, name, price, quantity, total')
      .eq('order_id', id)
      .order('id');
    if (itemsErr) throw new Error(itemsErr.message);
    previousItems = (itemsData ?? []) as typeof previousItems;
  }

  const updates: any = {};
  if (input.subjectRef  !== undefined) updates.subject_ref  = input.subjectRef?.trim()  || null;
  if (input.subjectType !== undefined) updates.subject_type = input.subjectType          || null;
  if (input.subjectInfo !== undefined) updates.subject_info = input.subjectInfo?.trim()  || null;
  if (input.clientName  !== undefined) updates.client_name  = input.clientName?.trim()   || null;
  if (input.clientPhone !== undefined) updates.client_phone = input.clientPhone?.trim()  || null;
  if (input.assignedTo  !== undefined) updates.assigned_to  = input.assignedTo           ?? null;
  if (input.assignedName !== undefined) updates.assigned_name = input.assignedName       ?? null;
  if (input.notes       !== undefined) updates.notes        = input.notes?.trim()        || null;

  // Lignes + total en une transaction (migration 248) : jamais un travail sans ses
  // lignes, jamais un montant payé inventé. Payé / annulé : le montant ne change plus ;
  // total sous les acomptes reçus ou travail modifié ailleurs : refusé.
  if (input.items !== undefined) {
    const { error: itemsError } = await supabase.rpc('update_service_order_items' as never, {
      p_order_id:   id,
      p_items:      input.items.map(i => ({
        service_id: i.service_id ?? null,
        name:       i.name,
        price:      i.price,
        quantity:   i.quantity,
      })),
      p_seen_total: input.seenTotal ?? null,
    } as never);
    if (itemsError) {
      const { message, hint } = itemsError as { message?: string; hint?: string };
      if (hint === 'service_order_changed') throw new ServiceOrderChangedError(message ?? 'Travail modifié entre-temps');
      throw new Error(message ?? 'Modification impossible');
    }
  }

  if (Object.keys(updates).length > 0 || input.items !== undefined) {
    const columns = 'id, business_id, order_number, status, total, paid_amount, subject_ref, subject_type, subject_info, client_name, client_phone, notes';
    // Seules les lignes ont changé (déjà enregistrées) : relecture pour le journal
    const { data: order, error } = Object.keys(updates).length > 0
      ? await supabase.from('service_orders').update(updates).eq('id', id).select(columns).single()
      : await supabase.from('service_orders').select(columns).eq('id', id).single();
    if (error) throw new Error(error.message);

    if (order) {
      if (before?.status === 'paye') {
        try {
          await syncServiceOrdersAccounting(order.business_id);
        } catch (syncError) {
          console.warn('[service-orders] accounting resync failed', syncError);
        }
      }

      const changes: Record<string, { before: unknown; after: unknown }> = {};
      const track = (key: string, prev: unknown, next: unknown) => {
        if (JSON.stringify(prev ?? null) !== JSON.stringify(next ?? null)) {
          changes[key] = { before: prev ?? null, after: next ?? null };
        }
      };
      track('subject_ref', before?.subject_ref, order.subject_ref);
      track('subject_type', before?.subject_type, order.subject_type);
      track('subject_info', before?.subject_info, order.subject_info);
      track('client_name', before?.client_name, order.client_name);
      track('client_phone', before?.client_phone, order.client_phone);
      track('notes', before?.notes, order.notes);
      track('total', before?.total, order.total);
      track('paid_amount', before?.paid_amount, order.paid_amount);
      if (input.items !== undefined) {
        track('items', previousItems, input.items.map(i => ({
          service_id: i.service_id ?? null,
          name:       i.name,
          price:      i.price,
          quantity:   i.quantity,
          total:      i.price * i.quantity,
        })));
      }

      logAction({
        business_id: order.business_id,
        action:      'service_order.updated',
        entity_type: 'service_order',
        entity_id:   id,
        user_id:     actor?.userId,
        user_name:   actor?.userName,
        metadata:    {
          order_number: order.order_number,
          status: order.status,
          paid_invoice: before?.status === 'paye',
          total: order.total,
          changes,
        },
      });
    }
  }
}

/**
 * Annule le travail tel que l'écran l'a montré (`seen`). Un versement encaissé entre-temps serait
 * compté comme rendu au client sans que personne n'ait dit de le rendre.
 */
export async function cancelServiceOrder(
  seen: Pick<ServiceOrder, 'id' | 'status' | 'paid_amount'>,
  actor?: ServiceOrderActor
): Promise<void> {
  const { data: order, error } = await supabase
    .from('service_orders')
    .update({ status: 'annule' })
    .eq('id', seen.id)
    .eq('status', seen.status)
    .eq('paid_amount', seen.paid_amount)
    .select('id, business_id, order_number, total')
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!order) {
    throw new ServiceOrderChangedError('Ce travail vient de changer (paiement ou statut). Vérifiez-le puis recommencez.');
  }

  logAction({
    business_id: order.business_id,
    action:      'service_order.cancelled',
    entity_type: 'service_order',
    entity_id:   order.id,
    user_id:     actor?.userId,
    user_name:   actor?.userName,
    metadata:    { order_number: order.order_number, total: order.total },
  });
}
