import { NextRequest, NextResponse } from 'next/server';
import { safeEqual } from '@/lib/safe-equal';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import { sendFcm, isFcmConfigured } from '@/lib/fcm';
import { deliveryFailedText } from '@/lib/order-delivery';
import { PROBLEM_REASONS, type ProblemReason } from '@domain/order-problem';
import { morningSummaryText, type MorningSummary } from '@/lib/morning-summary';
import type { Order } from '@pos-types';

export const runtime = 'nodejs';

/**
 * Alertes de l'équipe d'une boutique. Appelée uniquement par des triggers
 * (pg_net, secret CLIENT_PUSH_WEBHOOK_SECRET) :
 *
 * - rendez-vous (migration 186, `{ appointmentId, event }`) : nouvelle demande
 *   ('requested'), le client accepte une proposition ('accepted') ou annule ('cancelled') ;
 *   rappels d'une demande sans réponse ('reminder', puis 'last_call' — migration 252) ;
 * - migration 205, `{ kind, ... }` : nouvelle commande en ligne (`order`), nouvelle
 *   demande de prestation (`service_order`), commande attribuée à un livreur
 *   (`livreur_assigned` → téléphones de CE livreur uniquement) ; migration 206 : un livreur
 *   lève la main sur une commande (`livreur_claim` → l'équipe, pour l'attribuer) ;
 *   migration 218 : `delivery_failed` (non livrée → l'équipe) et `livreur_relaunch`
 *   (livraison relancée → téléphones du livreur) ; migration 219 : `livreur_cash`
 *   (argent reçu par la boutique → téléphones du livreur, c'est son reçu) ;
 *   migration 251 : `order_problem` (un client signale un problème, ou conteste la réponse) ;
 *   migration 260 : `morning_summary` (résumé du matin, `{ businessId, day }`, téléphones
 *   de l'espace partenaire seulement — sans les montants pour qui n'a pas view_analytics) ;
 *   migration 270 : `hotel_reservation` (demande de réservation faite en ligne, à confirmer).
 *
 * Destinataires boutique : navigateurs du dashboard (Web Push, push_subscriptions) et
 * téléphones de l'espace partenaire (FCM, partner_push_devices), membres encore en poste.
 */

type AppointmentRow = {
  id: string;
  business_id: string;
  client_name: string;
  service_name: string | null;
  requested_date: string;
  requested_slot: string;
  requested_time: string | null;
  scheduled_at: string | null;
  status: string;
};

type ShopEvent = 'requested' | 'reminder' | 'last_call' | 'accepted' | 'cancelled';
type Recipients = { fcm_tokens: string[]; web: { endpoint: string; p256dh: string; auth: string }[] };

/** Statut attendu au moment de l'envoi : l'alerte est sautée si la situation a déjà changé. */
const EXPECTED_STATUS: Record<ShopEvent, string> = {
  requested: 'requested', reminder: 'requested', last_call: 'requested', accepted: 'confirmed', cancelled: 'cancelled',
};

const SLOT: Record<string, string> = { morning: 'matin', afternoon: 'après-midi', evening: 'fin de journée' };

function isWebhookCall(req: NextRequest): boolean {
  const expected = process.env.CLIENT_PUSH_WEBHOOK_SECRET;
  const given = req.headers.get('x-webhook-secret');
  return !!expected && !!given && safeEqual(given, expected);
}

async function getWebPush() {
  const mod = await import('web-push');
  const webpush = mod.default;
  webpush.setVapidDetails(
    `mailto:${process.env.VAPID_EMAIL ?? 'admin@elm-app.click'}`,
    process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY!,
    process.env.VAPID_PRIVATE_KEY!,
  );
  return webpush;
}

type Alert = {
  businessId: string;
  title: string;
  body: string;
  tag: string;
  /** Page du dashboard ouverte au toucher (Web Push) ; null = pas d'envoi web */
  webUrl: string | null;
  /** Chemin de l'app (/partenaire/...) ouvert au toucher */
  appPath: string;
  /** Rappel sous le même tag : sonner à nouveau au lieu de remplacer l'alerte en silence */
  renotify?: boolean;
  /** `data.kind` de la notification de l'app : la mesure d'usage reconnaît son ouverture */
  kind?: string;
};

function siteUrl(): string {
  return (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
}

/** Envoie l'alerte aux navigateurs et aux téléphones donnés. */
async function deliver(
  admin: ReturnType<typeof getSupabaseAdmin>,
  alert: Alert,
  recipients: Recipients,
): Promise<{ web: number; app: number; webTotal: number; appTotal: number }> {
  const subs = alert.webUrl ? recipients.web ?? [] : [];

  // ── Dashboard web ──
  let webSent = 0;
  if (subs.length && process.env.VAPID_PRIVATE_KEY && process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY) {
    const webpush = await getWebPush();
    const payload = JSON.stringify({ title: alert.title, body: alert.body, url: alert.webUrl, vibrate: [200, 100, 200], tag: alert.tag, renotify: alert.renotify });
    const results = await Promise.allSettled(
      subs.map((sub) =>
        webpush
          .sendNotification({ endpoint: sub.endpoint, keys: { p256dh: sub.p256dh, auth: sub.auth } }, payload)
          .catch(async (err) => {
            if (err.statusCode === 410 || err.statusCode === 404) {
              await admin.from('push_subscriptions').delete().eq('endpoint', sub.endpoint);
            }
            throw err;
          }),
      ),
    );
    webSent = results.filter((r) => r.status === 'fulfilled').length;
  }

  // ── Espace partenaire de l'app ──
  let appSent = 0;
  const tokens = [...new Set(recipients.fcm_tokens ?? [])];
  if (tokens.length && isFcmConfigured()) {
    // Lien interne à l'app : ouvre l'espace partenaire sur le bon onglet
    const url = `${siteUrl()}${alert.appPath}`;
    const results = await Promise.all(
      tokens.map(async (fcmToken) => {
        const result = await sendFcm(fcmToken, { title: alert.title, body: alert.body, url, tag: alert.tag, kind: alert.kind });
        if (result === 'unregistered') {
          await admin.from('partner_push_devices').delete().eq('fcm_token', fcmToken);
        }
        return result;
      }),
    );
    appSent = results.filter((r) => r === 'sent').length;
  }
  return { web: webSent, app: appSent, webTotal: subs.length, appTotal: tokens.length };
}

async function shopRecipients(admin: ReturnType<typeof getSupabaseAdmin>, businessId: string): Promise<Recipients | null> {
  // Membres encore en poste uniquement (rôle owner/admin/manager pour les téléphones)
  const { data, error } = await admin.rpc('shop_alert_recipients', { p_business_id: businessId });
  if (error) {
    console.error('[client-push/shop-alert] recipients', error.message);
    return null;
  }
  return (data ?? { fcm_tokens: [], web: [] }) as unknown as Recipients;
}

const q = (id: string) => encodeURIComponent(id);

/** Nouvelle commande en ligne (migration 205) */
async function orderAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string): Promise<Alert | null> {
  const { data } = await admin
    .from('orders')
    .select('id, business_id, customer_name, total, delivery_type, status, source, business:businesses(currency)')
    .eq('id', orderId)
    .maybeSingle();
  const o = data as unknown as {
    id: string; business_id: string; customer_name: string | null; total: number;
    delivery_type: string | null; status: string; source: string | null;
    business: { currency: string | null } | null;
  } | null;
  if (!o || o.source !== 'boutique' || o.status === 'cancelled') return null;
  const total = new Intl.NumberFormat('fr-FR', {
    style: 'currency', currency: o.business?.currency || 'XOF', maximumFractionDigits: 0,
  }).format(o.total);
  const mode = o.delivery_type === 'delivery' ? 'à livrer' : 'à retirer';
  return {
    businessId: o.business_id,
    title: '🛍️ Nouvelle commande en ligne',
    body: `${o.customer_name?.trim() || 'Un client'} · ${total} · ${mode}`,
    tag: `shop-order-${o.id}`,
    webUrl: '/orders?tab=online',
    appPath: `/partenaire/commandes?business=${q(o.business_id)}&commande=${q(o.id)}`,
  };
}

/** Nouvelle demande de prestation (formulaire public / app, migration 205) */
async function serviceOrderAlert(admin: ReturnType<typeof getSupabaseAdmin>, serviceOrderId: string): Promise<Alert | null> {
  const { data } = await admin
    .from('service_orders')
    .select('id, business_id, client_name, subject_ref, source, status')
    .eq('id', serviceOrderId)
    .maybeSingle();
  const so = data as unknown as {
    id: string; business_id: string; client_name: string | null; subject_ref: string | null;
    source: string | null; status: string;
  } | null;
  if (!so || so.source !== 'public') return null;
  return {
    businessId: so.business_id,
    title: '🛠️ Nouvelle demande de prestation',
    body: `${so.client_name?.trim() || 'Un client'}${so.subject_ref ? ` · ${so.subject_ref}` : ''}`,
    tag: `shop-service-${so.id}`,
    // Le dashboard est déjà prévenu par /api/notify (webhook service_orders) : app seulement
    webUrl: null,
    appPath: `/partenaire/atelier?business=${q(so.business_id)}`,
  };
}

/** Commande attribuée à un livreur (migration 204) : ses téléphones seulement */
async function livreurAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string, relaunch = false) {
  const { data } = await admin
    .from('orders')
    .select('id, business_id, livreur_id, customer_name, delivery_address, delivery_status, status')
    .eq('id', orderId)
    .maybeSingle();
  const o = data as unknown as {
    id: string; business_id: string; livreur_id: string | null; customer_name: string | null;
    delivery_address: string | null; delivery_status: string | null; status: string;
  } | null;
  if (!o?.livreur_id || o.status === 'cancelled' || o.status === 'refunded' || o.delivery_status === 'delivered') {
    return null;
  }
  const { data: rec, error } = await admin.rpc('livreur_alert_recipients', { p_livreur_id: o.livreur_id });
  if (error) {
    console.error('[client-push/shop-alert] livreur recipients', error.message);
    return null;
  }
  const alert: Alert = {
    businessId: o.business_id,
    title: relaunch ? '🔁 Livraison à refaire' : '🛵 Nouvelle livraison',
    body: `${o.customer_name?.trim() || 'Client'}${o.delivery_address ? ` · ${o.delivery_address}` : ''}`,
    tag: `livreur-order-${o.id}`,
    webUrl: null,
    appPath: `/partenaire/livraisons?business=${q(o.business_id)}`,
  };
  const recipients = { fcm_tokens: (rec as { fcm_tokens?: string[] } | null)?.fcm_tokens ?? [], web: [] };
  return { alert, recipients };
}

/** ✋ Un livreur se charge d'une commande (migration 206) : à attribuer */
async function claimAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string): Promise<Alert | null> {
  const { data } = await admin
    .from('orders')
    .select('id, business_id, customer_name, status, livreur_id, livreur_claim_id, claim:livreurs!orders_livreur_claim_id_fkey(name)')
    .eq('id', orderId)
    .maybeSingle();
  const o = data as unknown as {
    id: string; business_id: string; customer_name: string | null; status: string;
    livreur_id: string | null; livreur_claim_id: string | null; claim: { name: string | null } | null;
  } | null;
  if (!o?.livreur_claim_id || o.livreur_id || (o.status !== 'pending' && o.status !== 'paid')) return null;
  return {
    businessId: o.business_id,
    title: `✋ ${o.claim?.name?.trim() || 'Un livreur'} se charge d'une commande`,
    body: `${o.customer_name?.trim() || 'Client'} · attribuez-la-lui une fois prête`,
    // Même tag que « Nouvelle commande » : la remplace, et disparaît à l'attribution
    tag: `shop-order-${o.id}`,
    webUrl: '/orders?tab=online',
    appPath: `/partenaire/commandes?business=${q(o.business_id)}&commande=${q(o.id)}`,
  };
}

/** Argent remis par le livreur et confirmé par la boutique, compte corrigé (migration 219),
 *  livreur payé par la boutique (migration 229), ou paiement déclaré hors espèces requalifié en espèces (migration 220) */
async function livreurCashAlert(admin: ReturnType<typeof getSupabaseAdmin>, entryId: number) {
  const { data } = await admin
    .from('livreur_cash_entries').select('id, business_id, livreur_id, kind, method, amount, note, order_label').eq('id', entryId).maybeSingle();
  // « collected » n'est envoyé que pour une requalification : un encaissement normal n'alerte pas
  if (!data?.livreur_id || data.kind === 'declared') return null;
  const [{ data: biz }, { data: rec, error }] = await Promise.all([
    admin.from('businesses').select('name, currency').eq('id', data.business_id).maybeSingle(),
    admin.rpc('livreur_alert_recipients', { p_livreur_id: data.livreur_id }),
  ]);
  if (error) {
    console.error('[client-push/shop-alert] livreur recipients', error.message);
    return null;
  }
  const amount = new Intl.NumberFormat('fr-FR', {
    style: 'currency', currency: biz?.currency || 'XOF', maximumFractionDigits: 0,
  }).format(Number(data.amount));
  const shop = biz?.name || 'La boutique';
  const body = data.kind === 'remitted'
    ? `${shop} confirme avoir reçu ${amount} de votre part.`
    : data.kind === 'paid'
      ? `${shop} indique vous avoir payé ${amount} en ${data.method === 'mobile_money' ? 'mobile money' : 'espèces'}.`
      : data.kind === 'collected'
        ? `${shop} indique que ${amount} ont été encaissés en espèces${data.order_label ? ` (${data.order_label})` : ''} : somme ajoutée à ce que vous devez remettre.`
        : `${shop} a retiré ${amount} de ce que vous devez remettre${data.note ? ` : ${data.note}` : ''}.`;
  const alert: Alert = {
    businessId: data.business_id,
    title: data.kind === 'remitted' ? '✅ Argent bien reçu' : data.kind === 'paid' ? '💵 Paiement de la boutique' : '✏️ Compte corrigé',
    body,
    tag: `livreur-cash-${data.id}`,
    webUrl: null,
    appPath: `/partenaire/livraisons?business=${q(data.business_id)}`,
  };
  return { alert, recipients: { fcm_tokens: (rec as { fcm_tokens?: string[] } | null)?.fcm_tokens ?? [], web: [] } };
}

/** Un client a choisi ce livreur pour sa commande (migration 232) : tous ses téléphones */
async function clientLivreurRequestAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string) {
  const { data } = await admin
    .from('orders').select('id, business_id, customer_name, delivery_address, client_livreur_status')
    .eq('id', orderId).maybeSingle();
  if (!data || data.client_livreur_status !== 'pending') return null;
  const [{ data: biz }, { data: rec, error }] = await Promise.all([
    admin.from('businesses').select('name').eq('id', data.business_id).maybeSingle(),
    admin.rpc('client_livreur_recipients', { p_order_id: data.id }),
  ]);
  if (error) {
    console.error('[client-push/shop-alert] livreur_client recipients', error.message);
    return null;
  }
  const firstName = data.customer_name?.trim().split(/\s+/)[0] || 'Un client';
  const alert: Alert = {
    businessId: data.business_id,
    title: '🛵 Un client vous choisit',
    body: `${firstName} veut que vous livriez sa commande ${biz?.name ? `de ${biz.name}` : ''}${data.delivery_address ? ` · ${data.delivery_address}` : ''}. Répondez dans « Mes livraisons ».`,
    tag: `livreur-client-${data.id}`,
    webUrl: null,
    appPath: '/partenaire/livraisons',
  };
  return { alert, recipients: { fcm_tokens: (rec as { fcm_tokens?: string[] } | null)?.fcm_tokens ?? [], web: [] } };
}

/** Le livreur choisi par le client a répondu (migration 232) : la boutique */
async function clientLivreurAnswerAlert(
  admin: ReturnType<typeof getSupabaseAdmin>, orderId: string, event: string | undefined,
): Promise<Alert | null> {
  const { data } = await admin
    .from('orders').select('id, business_id, customer_name, status, client_livreur_label, client_livreur_status')
    .eq('id', orderId).maybeSingle();
  if (!data || (data.status !== 'pending' && data.status !== 'paid')) return null;
  const raised = event === 'raised' && data.client_livreur_status === 'raised';
  const declined = event === 'declined' && data.client_livreur_status === 'declined';
  if (!raised && !declined) return null;
  const who = data.client_livreur_label || 'Le livreur du client';
  return {
    businessId: data.business_id,
    title: raised ? `✋ ${who} est prêt à livrer` : `${who} ne livrera pas`,
    body: raised
      ? `${data.customer_name?.trim() || 'Client'} · ${data.status === 'paid' ? 'confiez-lui la commande' : 'encaissez puis confiez-lui la commande'}`
      : `${data.customer_name?.trim() || 'Client'} · livrez-la avec vos livreurs`,
    tag: `shop-order-${data.id}`,
    webUrl: '/orders?tab=online',
    appPath: `/partenaire/commandes?business=${q(data.business_id)}&commande=${q(data.id)}`,
  };
}

/** Une boutique demande à rattacher ce livreur par son code ELM (migration 231) : tous ses téléphones */
async function livreurLinkAlert(admin: ReturnType<typeof getSupabaseAdmin>, requestId: string) {
  const { data } = await admin
    .from('livreur_link_requests').select('id, business_id, status').eq('id', requestId).maybeSingle();
  if (!data || data.status !== 'pending') return null;
  const [{ data: biz }, { data: rec, error }] = await Promise.all([
    admin.from('businesses').select('name').eq('id', data.business_id).maybeSingle(),
    admin.rpc('livreur_link_recipients', { p_request_id: data.id }),
  ]);
  if (error) {
    console.error('[client-push/shop-alert] livreur_link recipients', error.message);
    return null;
  }
  const alert: Alert = {
    businessId: data.business_id,
    title: '🛵 Nouvelle boutique',
    body: `${biz?.name || 'Une boutique'} veut vous ajouter à ses livreurs. Acceptez ou refusez dans « Mes livraisons ».`,
    tag: `livreur-link-${data.id}`,
    webUrl: null,
    appPath: '/partenaire/livraisons',
  };
  return { alert, recipients: { fcm_tokens: (rec as { fcm_tokens?: string[] } | null)?.fcm_tokens ?? [], web: [] } };
}

/** Livraison non aboutie (migration 218) : à relancer, confier à un autre ou annuler */
async function failedAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string): Promise<Alert | null> {
  const { data } = await admin
    .from('orders')
    .select('id, business_id, customer_name, status, delivery_failed_at, delivery_failed_reason, delivery_failed_note')
    .eq('id', orderId)
    .maybeSingle();
  if (!data?.delivery_failed_at || (data.status !== 'pending' && data.status !== 'paid')) return null;
  return {
    businessId: data.business_id,
    title: '⚠️ Commande non livrée',
    body: [
      data.customer_name?.trim() || 'Client',
      deliveryFailedText(data as unknown as Order) || 'à relancer',
    ].join(' · '),
    // Pas « shop-order- » : cette alerte-là est retirée dès qu'un livreur est attribué
    tag: `shop-echec-${data.id}`,
    webUrl: '/orders?tab=online',
    appPath: `/partenaire/commandes?business=${q(data.business_id)}&commande=${q(data.id)}`,
  };
}

/** Un client signale un problème, ou conteste la réponse (migration 251) : à répondre sous 24 h */
async function problemAlert(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string): Promise<Alert | null> {
  const [{ data: order }, { data: row }] = await Promise.all([
    admin.from('orders').select('id, business_id, customer_name').eq('id', orderId).maybeSingle(),
    admin.from('order_problems' as never).select('reason, shop_answer')
      .eq('order_id', orderId).eq('status', 'open').maybeSingle(),
  ]);
  const problem = row as { reason: ProblemReason; shop_answer: string | null } | null;
  if (!order || !problem) return null;
  const client = order.customer_name?.trim() || 'Un client';
  return {
    businessId: order.business_id,
    title: problem.shop_answer ? '⚠️ Problème toujours pas réglé' : '⚠️ Un client signale un problème',
    body: `${client} · ${PROBLEM_REASONS[problem.reason]}. Répondez sous 24 h.`,
    tag: `shop-probleme-${order.id}`,
    webUrl: `/orders?order=${q(order.id)}`,
    appPath: `/partenaire/commandes?business=${q(order.business_id)}&commande=${q(order.id)}`,
  };
}

/** Demande de réservation d'hôtel faite en ligne (migration 270) : à confirmer ou refuser */
async function hotelReservationAlert(admin: ReturnType<typeof getSupabaseAdmin>, reservationId: string): Promise<Alert | null> {
  const { data } = await admin
    .from('hotel_reservations')
    .select('id, business_id, status, source, check_in, check_out, room:hotel_rooms(number), guest:hotel_guests(full_name)')
    .eq('id', reservationId)
    .maybeSingle();
  const r = data as unknown as {
    id: string; business_id: string; status: string; source: string | null; check_in: string; check_out: string;
    room: { number: string } | null; guest: { full_name: string } | null;
  } | null;
  if (!r || r.source !== 'public' || r.status !== 'requested') return null;
  const day = (d: string) => new Date(`${d}T12:00:00`).toLocaleDateString('fr-FR', { day: 'numeric', month: 'short' });
  return {
    businessId: r.business_id,
    title: '🏨 Demande de réservation',
    // L'espace partenaire de l'appli n'a pas de module hôtel : dire où répondre
    body: `${r.guest?.full_name?.trim() || 'Un client'} · chambre ${r.room?.number ?? '?'} · ${day(r.check_in)} → ${day(r.check_out)}. À confirmer sur elm-app.click, menu Hôtel.`,
    tag: `shop-hotel-${r.id}`,
    webUrl: '/hotel?tab=reservations',
    // Chemin compris par les versions installées (1.3.0) : ouvre l'espace, sans onglet hôtel
    appPath: `/partenaire/livraisons?business=${q(r.business_id)}&ecran=ma-boutique`,
  };
}

export async function POST(req: NextRequest) {
  if (!isWebhookCall(req)) return NextResponse.json({ error: 'Non autorisé' }, { status: 403 });
  const payload = await req.json().catch(() => ({})) as {
    appointmentId?: string; event?: string; kind?: string; orderId?: string; serviceOrderId?: string;
    entryId?: number; requestId?: string; businessId?: string; day?: string; reservationId?: string;
  };
  const admin = getSupabaseAdmin();

  if (payload.kind === 'order' || payload.kind === 'service_order' || payload.kind === 'livreur_claim'
      || payload.kind === 'delivery_failed' || payload.kind === 'order_problem' || payload.kind === 'hotel_reservation') {
    const id = payload.kind === 'service_order' ? payload.serviceOrderId
      : payload.kind === 'hotel_reservation' ? payload.reservationId
      : payload.orderId;
    if (!id) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const alert = payload.kind === 'order' ? await orderAlert(admin, id)
      : payload.kind === 'livreur_claim' ? await claimAlert(admin, id)
      : payload.kind === 'delivery_failed' ? await failedAlert(admin, id)
      : payload.kind === 'order_problem' ? await problemAlert(admin, id)
      : payload.kind === 'hotel_reservation' ? await hotelReservationAlert(admin, id)
      : await serviceOrderAlert(admin, id);
    if (!alert) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const recipients = await shopRecipients(admin, alert.businessId);
    if (!recipients) return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
    const sent = await deliver(admin, alert, recipients);
    console.info('[client-push/shop-alert]', payload.kind, id, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'livreur_assigned' || payload.kind === 'livreur_relaunch') {
    if (!payload.orderId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const res = await livreurAlert(admin, payload.orderId, payload.kind === 'livreur_relaunch');
    if (!res) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const sent = await deliver(admin, res.alert, res.recipients);
    console.info('[client-push/shop-alert]', payload.kind, payload.orderId, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'livreur_client') {
    if (!payload.orderId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const res = await clientLivreurRequestAlert(admin, payload.orderId);
    if (!res) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const sent = await deliver(admin, res.alert, res.recipients);
    console.info('[client-push/shop-alert] livreur_client', payload.orderId, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'client_livreur') {
    if (!payload.orderId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const alert = await clientLivreurAnswerAlert(admin, payload.orderId, payload.event);
    if (!alert) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const recipients = await shopRecipients(admin, alert.businessId);
    if (!recipients) return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
    const sent = await deliver(admin, alert, recipients);
    console.info('[client-push/shop-alert] client_livreur', payload.orderId, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'livreur_link') {
    if (!payload.requestId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const res = await livreurLinkAlert(admin, payload.requestId);
    if (!res) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const sent = await deliver(admin, res.alert, res.recipients);
    console.info('[client-push/shop-alert] livreur_link', payload.requestId, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'livreur_cash') {
    if (!payload.entryId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const res = await livreurCashAlert(admin, payload.entryId);
    if (!res) return NextResponse.json({ ok: true, skipped: 'not applicable' });
    const sent = await deliver(admin, res.alert, res.recipients);
    console.info('[client-push/shop-alert] livreur_cash', payload.entryId, sent);
    return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
  }

  if (payload.kind === 'morning_summary') {
    if (!payload.businessId || !payload.day) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    return morningSummaryAlert(admin, payload.businessId, payload.day);
  }

  return appointmentAlert(admin, payload.appointmentId, payload.event);
}

/** Résumé du matin (migration 260) : relu au moment de l'envoi, deux versions du texte */
async function morningSummaryAlert(admin: ReturnType<typeof getSupabaseAdmin>, businessId: string, day: string) {
  const { data, error } = await admin.rpc('morning_summary_payload', { p_business_id: businessId, p_day: day });
  if (error) {
    console.error('[client-push/shop-alert] morning_summary', error.message);
    return NextResponse.json({ error: 'Résumé indisponible' }, { status: 500 });
  }
  const payload = data as unknown as {
    summary: MorningSummary | null; with_figures: string[]; without_figures: string[];
  } | null;
  const summary = payload?.summary;
  if (!summary) return NextResponse.json({ ok: true, skipped: 'unknown business' });

  const sent = { app: 0 };
  for (const withFigures of [true, false]) {
    const tokens = (withFigures ? payload.with_figures : payload.without_figures) ?? [];
    const text = tokens.length ? morningSummaryText(summary, withFigures) : null;
    if (!text) continue;
    const res = await deliver(admin, {
      businessId,
      title: text.title,
      body: text.body,
      // Remplace le résumé de la veille s'il est encore affiché
      tag: `shop-matin-${businessId}`,
      webUrl: null,
      appPath: text.appPath,
      // Son lien mène à Commandes, Atelier, « À la une »… : seul ce type dit que
      // c'est le résumé qui a été ouvert (Analytics.pushOpened)
      kind: 'morning_summary',
    }, { fcm_tokens: tokens, web: [] });
    sent.app += res.app;
  }
  console.info('[client-push/shop-alert] morning_summary', businessId, day, sent);
  return NextResponse.json({ ok: true, sent });
}

/** Rendez-vous (migration 186) */
async function appointmentAlert(
  admin: ReturnType<typeof getSupabaseAdmin>,
  appointmentId: string | undefined,
  rawEvent: string | undefined,
) {
  const event: ShopEvent = rawEvent && Object.keys(EXPECTED_STATUS).includes(rawEvent) ? rawEvent as ShopEvent : 'requested';
  const reminder = event === 'reminder' || event === 'last_call';
  if (!appointmentId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
  const { data: row } = await admin
    .from('appointments')
    .select('id, business_id, client_name, service_name, requested_date, requested_slot, requested_time, scheduled_at, status')
    .eq('id', appointmentId)
    .maybeSingle();
  if (!row) return NextResponse.json({ error: 'Rendez-vous introuvable' }, { status: 404 });
  const a = row as unknown as AppointmentRow;
  if (a.status !== EXPECTED_STATUS[event]) return NextResponse.json({ ok: true, skipped: 'already handled' });

  const service = a.service_name ? ` · ${a.service_name}` : '';
  let title: string;
  let body: string;
  if (event === 'requested' || reminder) {
    const day = new Date(`${a.requested_date}T12:00:00`).toLocaleDateString('fr-FR', {
      weekday: 'long', day: 'numeric', month: 'long',
    });
    const when = a.requested_slot === 'exact' && a.requested_time ? a.requested_time.slice(0, 5) : SLOT[a.requested_slot] ?? '';
    title = event === 'last_call' ? '⏰ Dernier rappel : rendez-vous sans réponse'
      : event === 'reminder' ? '⏰ Un client attend votre réponse'
      : '📅 Nouvelle demande de rendez-vous';
    body = `${a.client_name} · ${day}${when ? `, ${when}` : ''}${service}. ${
      reminder ? 'Confirmez, proposez une autre heure ou refusez.' : 'Répondez pour confirmer.'}`;
  } else {
    const at = a.scheduled_at
      ? new Date(a.scheduled_at).toLocaleString('fr-FR', {
          weekday: 'long', day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit', timeZone: 'Africa/Dakar',
        })
      : '';
    if (event === 'accepted') {
      title = '✅ Rendez-vous accepté';
      body = `${a.client_name} a accepté votre proposition${at ? ` : ${at}` : ''}${service}.`;
    } else {
      title = '❌ Rendez-vous annulé';
      body = `${a.client_name} a annulé son rendez-vous${at ? ` du ${at}` : ''}${service}. Le créneau est libre.`;
    }
  }
  const tag = `shop-rdv-${a.id}`;

  const recipients = await shopRecipients(admin, a.business_id);
  if (!recipients) return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
  const sent = await deliver(admin, {
    businessId: a.business_id,
    title,
    body,
    tag,
    webUrl: '/services?tab=rendezvous',
    appPath: `/partenaire/rendez-vous?business=${q(a.business_id)}`,
    renotify: reminder,
  }, recipients);
  console.info('[client-push/shop-alert]', a.id, { event, web: `${sent.web}/${sent.webTotal}`, app: `${sent.app}/${sent.appTotal}` });
  return NextResponse.json({ ok: true, sent: { web: sent.web, app: sent.app } });
}
