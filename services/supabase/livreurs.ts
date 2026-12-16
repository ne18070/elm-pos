import { supabase } from './client';
import { q } from './q';
import { normalizePhone } from './clients';

// eslint-disable-next-line @typescript-eslint/no-explicit-any

export interface Livreur {
  id: string;
  business_id: string;
  name: string;
  phone: string;
  is_active: boolean;
  notes?: string | null;
  /** Compte du personnel (rôle livreur) rattaché à cette fiche — migration 204. */
  user_id?: string | null;
  /** Les frais des commandes qu'il livre lui reviennent (migration 229) ; absent : pas encore appliquée */
  keeps_delivery_fee?: boolean;
  /** Livreur choisi par un client, hors équipe (migration 232) */
  is_guest?: boolean;
  /** Profil livreur ELM du compte (migration 230) ; absent : pas de compte ou migration pas appliquée */
  profile_id?: string | null;
  created_at: string;
}

/**
 * Codes livreur ELM (« LV-7K3Q9P », migration 230) des fiches reliées à un compte,
 * par id de fiche. Vide si la migration 230 n'est pas appliquée.
 */
export async function getLivreurCodes(livreurs: Livreur[]): Promise<Record<string, string>> {
  const ids = Array.from(new Set(livreurs.map((l) => l.profile_id).filter((id): id is string => !!id)));
  if (ids.length === 0) return {};
  const { data, error } = await supabase.from('livreur_profiles').select('id, code').in('id', ids);
  if (error || !data) return {};
  const byProfile = new Map<string, string>(data.map((p): [string, string] => [p.id, p.code]));
  const out: Record<string, string> = {};
  for (const l of livreurs) {
    const code = l.profile_id ? byProfile.get(l.profile_id) : undefined;
    if (code) out[l.id] = code;
  }
  return out;
}

export type LivreurForm = {
  name: string;
  phone: string;
  is_active: boolean;
  notes?: string | null;
  keeps_delivery_fee?: boolean;
};

export async function getLivreurs(businessId: string): Promise<Livreur[]> {
  const rows = await q<Livreur[]>(
    supabase.from('livreurs').select('*').eq('business_id', businessId).eq('is_active', true).order('name'),
  );
  return rows ?? [];
}

export async function getAllLivreurs(businessId: string): Promise<Livreur[]> {
  const rows = await q<Livreur[]>(
    supabase.from('livreurs').select('*').eq('business_id', businessId).order('name'),
  );
  // Fiches de livreurs invités (choisis par un client, migration 232) : pas dans l'équipe
  return (rows ?? []).filter((l) => !l.is_guest);
}

/** Autre livreur de la liste qui a déjà ce numéro (un numéro = un livreur, migration 235). */
export function livreurWithPhone(livreurs: Livreur[], phone: string | null | undefined, exceptId?: string): Livreur | null {
  const key = normalizePhone(phone);
  if (!key) return null;
  return livreurs.find((l) => l.id !== exceptId && !l.is_guest && normalizePhone(l.phone) === key) ?? null;
}

export async function createLivreur(businessId: string, form: LivreurForm): Promise<Livreur> {
  return q<Livreur>(
    supabase.from('livreurs').insert({ business_id: businessId, ...form }).select().single(),
  );
}

export async function updateLivreur(id: string, form: Partial<LivreurForm>): Promise<Livreur> {
  return q<Livreur>(supabase.from('livreurs').update(form).eq('id', id).select().single());
}

export async function deleteLivreur(id: string): Promise<void> {
  await q(supabase.from('livreurs').delete().eq('id', id));
}

/**
 * Attribue (ou retire, `null`) le livreur d'une commande — RPC de la migration 204 :
 * réservé à l'équipe, passe la commande « À livrer » (`assigned`) ou la remet en attente.
 */
export async function assignLivreur(orderId: string, livreurId: string | null): Promise<void> {
  await q(supabase.rpc('assign_order_livreur', { p_order_id: orderId, p_livreur_id: livreurId }));
}

/** « Démarrer la livraison » (livreur) : la commande passe « En cours de livraison » (migration 204). */
export async function startOrderDelivery(orderId: string): Promise<void> {
  await q(supabase.rpc('start_order_delivery', { p_order_id: orderId }));
}

// ── Non livrée, relance, « J'arrive » (migration 218) ─────────────────────

/** La commande revient « à livrer » : la boutique et le client sont prévenus. */
export async function reportDeliveryFailed(orderId: string, reason: string, note: string): Promise<void> {
  await q(supabase.rpc('report_delivery_failed', { p_order_id: orderId, p_reason: reason, p_note: note }));
}

/** La boutique relance une livraison non aboutie : le livreur est prévenu. */
export async function relaunchOrderDelivery(orderId: string): Promise<void> {
  await q(supabase.rpc('relaunch_order_delivery', { p_order_id: orderId }));
}

/** Renvoie false si aucun téléphone du client ne peut être prévenu. */
export async function announceDeliveryArrival(orderId: string): Promise<boolean> {
  return (await q<boolean>(supabase.rpc('announce_delivery_arrival', { p_order_id: orderId }) as never)) === true;
}

// ── ✋ « Je m'en charge » (migration 206) ─────────────────────────────────

/** Commande à livrer pas encore attribuée, vue par un livreur (sans téléphone client). */
export interface ClaimableOrder {
  id: string;
  created_at: string;
  status: string;
  delivery_status: string;
  total: number;
  customer_name: string | null;
  delivery_address: string | null;
  item_count: number;
  cash_on_delivery: boolean;
  claimed_by_me: boolean;
  claimed_by_other: boolean;
  /** Commandes en cours du livreur (mains levées + attribuées, hors « Payée · Livrée »). */
  my_open_count: number;
  claim_limit: number;
}

export async function getClaimableOrders(businessId: string): Promise<ClaimableOrder[]> {
  const { data, error } = await supabase.rpc('livreur_claimable_orders', { p_business_id: businessId });
  if (error) throw error;
  return (data ?? []) as unknown as ClaimableOrder[];
}

/** ✋ Le livreur se propose (3 commandes en cours au plus — LIMITE_LIVRAISONS). */
export async function claimOrderDelivery(orderId: string): Promise<void> {
  await q(supabase.rpc('claim_order_delivery', { p_order_id: orderId }));
}

export async function releaseOrderClaim(orderId: string): Promise<void> {
  await q(supabase.rpc('release_order_claim', { p_order_id: orderId }));
}

/** Compte livreur et appli installée, par fiche livreur — migration 207. */
export interface LivreurAppStatus {
  livreur_id: string;
  /** Compte du personnel (rôle livreur) relié à la fiche */
  has_account: boolean;
  /** Un de ses téléphones reçoit les alertes de la boutique (appli ouverte au moins une fois) */
  has_app: boolean;
}

/**
 * Livreurs actifs : ont-ils un compte et l'appli ? Sans l'appli, la boutique les
 * prévient par WhatsApp (commande + lien de téléchargement). Équipe uniquement.
 */
export async function getLivreursAppStatus(businessId: string): Promise<Record<string, LivreurAppStatus>> {
  const rows = await q<LivreurAppStatus[]>(supabase.rpc('livreurs_app_status', { p_business_id: businessId }));
  return Object.fromEntries((rows ?? []).map((r) => [r.livreur_id, r]));
}

/**
 * Rattache une fiche livreur à un compte du personnel (rôle livreur) — `null` pour
 * détacher. La fiche créée automatiquement pour ce compte est désactivée et ses
 * livraisons en cours passent sur cette fiche (RPC, migration 204).
 */
export async function linkLivreurAccount(livreurId: string, userId: string | null): Promise<void> {
  await q(supabase.rpc('link_livreur_account', { p_livreur_id: livreurId, p_user_id: userId as string }));
}

function toWhatsAppPhone(phone: string): string {
  const cleaned = phone.replace(/\s+/g, '').replace(/[^\d+]/g, '');
  if (cleaned.startsWith('+')) return cleaned;
  return `+${cleaned}`;
}

export async function sendDeliveryConfirmationToClient(
  config: { phone_number_id: string; access_token: string; business_id: string },
  order: { id: string; customer_name?: string; customer_phone?: string; total: number },
  msgTemplate?: string | null,
): Promise<void> {
  if (!order.customer_phone) return;
  const phone = toWhatsAppPhone(order.customer_phone);
  const orderId = order.id.slice(0, 8).toUpperCase();

  const defaultTemplate =
    `✅ *Votre commande a été livrée !*\n\n` +
    `📦 *Commande :* #{commande}\n` +
    `💰 *Total :* {total} FCFA\n\n` +
    `Merci pour votre confiance ! 🙏`;

  const body = (msgTemplate || defaultTemplate)
    .replace(/\{commande\}/gi, orderId)
    .replace(/\{total\}/gi, String(order.total))
    .replace(/\{nom_client\}/gi, order.customer_name ?? '');

  const res = await fetch(
    `https://graph.facebook.com/v19.0/${config.phone_number_id}/messages`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${config.access_token}` },
      body: JSON.stringify({ messaging_product: 'whatsapp', to: phone, type: 'text', text: { body } }),
    },
  );
  if (!res.ok) {
    const data = await res.json().catch(() => ({}));
    throw new Error(data?.error?.message ?? `Erreur API Meta (${res.status})`);
  }

  await supabase.from('whatsapp_messages').insert({
    business_id:  config.business_id,
    from_phone:   phone,
    direction:    'outbound',
    message_type: 'text',
    body,
    order_id:     order.id,
    status:       'sent',
  });
}

export async function sendLocationToLivreur(
  config: { phone_number_id: string; access_token: string },
  livreur: Livreur,
  order: {
    id: string;
    customer_name?: string;
    customer_phone?: string;
    delivery_address?: string;
    delivery_location?: { latitude: number; longitude: number } | null;
    total: number;
  },
): Promise<void> {
  const phone = toWhatsAppPhone(livreur.phone);
  const orderId = order.id.slice(0, 8).toUpperCase();

  let body = `🚗 *Nouvelle livraison assignée !*\n\n`;
  body += `👤 *Client :* ${order.customer_name ?? 'N/A'} (${order.customer_phone ?? 'N/A'})\n`;
  body += `📦 *Commande :* #${orderId}\n`;
  body += `💰 *Total :* ${order.total} FCFA\n\n`;
  body += `📍 *Adresse :* ${order.delivery_address ?? 'Non précisée'}`;

  if (order.delivery_location?.latitude && order.delivery_location?.longitude) {
    body += `\n🗺️ https://www.google.com/maps?q=${order.delivery_location.latitude},${order.delivery_location.longitude}`;
  }

  const res = await fetch(
    `https://graph.facebook.com/v19.0/${config.phone_number_id}/messages`,
    {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${config.access_token}`,
      },
      body: JSON.stringify({
        messaging_product: 'whatsapp',
        to: phone,
        type: 'text',
        text: { body },
      }),
    },
  );

  if (!res.ok) {
    const data = await res.json().catch(() => ({}));
    const msg = data?.error?.message ?? `Erreur API Meta (${res.status})`;
    throw new Error(msg);
  }
}

// ── Profil livreur ELM (migration 230) ─────────────────────────────────────

export interface MyLivreurProfile {
  id: string;
  /** « LV-7K3Q9P » : à donner à une boutique ou à un client */
  code: string;
  name: string;
  phone: string | null;
  /** Boutiques où ce compte est livreur actif */
  businesses: { id: string; name: string; currency?: string }[];
}

/** Profil ELM du livreur connecté ; null s'il n'est livreur nulle part ou sans la migration 230. */
export async function getMyLivreurProfile(): Promise<MyLivreurProfile | null> {
  const { data, error } = await supabase.rpc('my_livreur_profile');
  if (error || !data) return null;
  return data as unknown as MyLivreurProfile;
}

export async function updateMyLivreurProfile(name: string, phone: string): Promise<void> {
  await q(supabase.rpc('update_my_livreur_profile', { p_name: name, p_phone: phone }));
}

// ── Plusieurs boutiques (migration 231) ────────────────────────────────────

/** Livraison d'une des boutiques du livreur, avec le nom et la devise de la boutique */
export type MyDelivery = import('@pos-types').Order & { business_name: string; currency: string };

/**
 * Livraisons du livreur connecté dans TOUTES ses boutiques, en une lecture.
 * null : migration 231 absente (l'appelant lit alors boutique par boutique).
 */
export async function getMyDeliveriesAllShops(): Promise<MyDelivery[] | null> {
  const { data, error } = await supabase.rpc('livreur_my_deliveries');
  if (error) {
    if (error.code === 'PGRST202' || error.code === '42883') return null;
    throw error;
  }
  return (data ?? []) as unknown as MyDelivery[];
}

export interface LivreurLinkRequest {
  id: string;
  /** « Awa D. » : la boutique ne voit rien d'autre avant l'accord */
  livreur_name: string;
  created_at: string;
}

/** La boutique demande à rattacher le livreur de ce code ELM ; il accepte dans son espace. */
export async function requestLivreurLink(businessId: string, code: string): Promise<LivreurLinkRequest> {
  return q<LivreurLinkRequest>(
    supabase.rpc('request_livreur_link', { p_business_id: businessId, p_code: code }) as never,
  );
}

/** Demandes en attente de la boutique ; vide sans la migration 231. */
export async function getLivreurLinkRequests(businessId: string): Promise<LivreurLinkRequest[]> {
  const { data, error } = await supabase.rpc('business_livreur_link_requests', { p_business_id: businessId });
  if (error) return [];
  return (data ?? []) as LivreurLinkRequest[];
}

export async function cancelLivreurLinkRequest(requestId: string): Promise<void> {
  await q(supabase.rpc('cancel_livreur_link_request', { p_request_id: requestId }));
}

export interface MyLivreurLinkRequest {
  id: string;
  business_id: string;
  business_name: string;
  business_address: string | null;
  created_at: string;
}

/** Boutiques qui demandent à rattacher le livreur connecté ; vide sans la migration 231. */
export async function getMyLivreurLinkRequests(): Promise<MyLivreurLinkRequest[]> {
  const { data, error } = await supabase.rpc('my_livreur_link_requests');
  if (error) return [];
  return (data ?? []) as MyLivreurLinkRequest[];
}

export async function answerLivreurLinkRequest(requestId: string, accept: boolean): Promise<void> {
  await q(supabase.rpc('answer_livreur_link_request', { p_request_id: requestId, p_accept: accept }));
}

// ── Livreur choisi par le client (migration 232) ───────────────────────────

/** Commande où un client a choisi ce livreur, pas encore confiée */
export interface ClientLivreurRequest {
  id: string;
  created_at: string;
  business_id: string;
  business_name: string;
  business_address: string | null;
  /** Prénom seulement */
  customer_name: string | null;
  delivery_address: string | null;
  item_count: number;
  paid: boolean;
  /** ✋ Il a déjà dit oui */
  raised: boolean;
}

/** Vide sans la migration 232. */
export async function getClientLivreurRequests(): Promise<ClientLivreurRequest[]> {
  const { data, error } = await supabase.rpc('livreur_client_requests');
  if (error) return [];
  return (data ?? []) as ClientLivreurRequest[];
}

/** ✋ D'accord pour livrer, ou refus. */
export async function respondClientLivreur(orderId: string, accept: boolean): Promise<void> {
  await q(supabase.rpc('respond_client_livreur', { p_order_id: orderId, p_accept: accept }));
}

/** Boutique : confie la commande (payée, main levée) au livreur choisi par le client. */
export async function assignClientLivreur(orderId: string): Promise<void> {
  await q(supabase.rpc('assign_client_livreur', { p_order_id: orderId }));
}

/** Boutique : écarte le livreur du client et livre avec ses livreurs. */
export async function dismissClientLivreur(orderId: string): Promise<void> {
  await q(supabase.rpc('dismiss_client_livreur', { p_order_id: orderId }));
}
