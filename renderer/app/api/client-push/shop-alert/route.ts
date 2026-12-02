import { NextRequest, NextResponse } from 'next/server';
import { safeEqual } from '@/lib/safe-equal';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import { sendFcm, isFcmConfigured } from '@/lib/fcm';

export const runtime = 'nodejs';

/**
 * Rendez-vous (migration 186) → alerte à la boutique : nouvelle demande
 * (event 'requested'), le client accepte une proposition ('accepted') ou annule
 * ('cancelled'). Destinataires :
 * navigateurs du dashboard (Web Push, push_subscriptions) et téléphones de l'espace
 * partenaire de l'app (FCM, partner_push_devices). Appelée uniquement par le trigger
 * trg_appointments_shop_alert (pg_net, secret CLIENT_PUSH_WEBHOOK_SECRET).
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

type ShopEvent = 'requested' | 'accepted' | 'cancelled';
type Recipients = { fcm_tokens: string[]; web: { endpoint: string; p256dh: string; auth: string }[] };

/** Statut attendu au moment de l'envoi : l'alerte est sautée si la situation a déjà changé. */
const EXPECTED_STATUS: Record<ShopEvent, string> = { requested: 'requested', accepted: 'confirmed', cancelled: 'cancelled' };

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

export async function POST(req: NextRequest) {
  if (!isWebhookCall(req)) return NextResponse.json({ error: 'Non autorisé' }, { status: 403 });
  const { appointmentId, event: rawEvent } = await req.json().catch(() => ({}));
  const event: ShopEvent = rawEvent === 'accepted' || rawEvent === 'cancelled' ? rawEvent : 'requested';
  if (!appointmentId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });

  const admin = getSupabaseAdmin();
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
  if (event === 'requested') {
    const day = new Date(`${a.requested_date}T12:00:00`).toLocaleDateString('fr-FR', {
      weekday: 'long', day: 'numeric', month: 'long',
    });
    const when = a.requested_slot === 'exact' && a.requested_time ? a.requested_time.slice(0, 5) : SLOT[a.requested_slot] ?? '';
    title = '📅 Nouvelle demande de rendez-vous';
    body = `${a.client_name} · ${day}${when ? `, ${when}` : ''}${service}. Répondez pour confirmer.`;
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

  // Membres encore en poste uniquement (rôle owner/admin/manager pour les téléphones)
  const { data: recipientsData, error: recipientsError } = await admin.rpc('shop_alert_recipients', {
    p_business_id: a.business_id,
  });
  if (recipientsError) {
    console.error('[client-push/shop-alert] recipients', recipientsError.message);
    return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
  }
  const recipients = (recipientsData ?? { fcm_tokens: [], web: [] }) as unknown as Recipients;
  const subs = recipients.web ?? [];

  // ── Dashboard web ──
  let webSent = 0;
  if (subs.length && process.env.VAPID_PRIVATE_KEY && process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY) {
    const webpush = await getWebPush();
    const payload = JSON.stringify({ title, body, url: '/services?tab=rendezvous', vibrate: [200, 100, 200], tag });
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
    const site = (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
    // Lien interne à l'app : ouvre l'espace partenaire sur Atelier › Rendez-vous
    const url = `${site}/partenaire/rendez-vous?business=${encodeURIComponent(a.business_id)}`;
    const results = await Promise.all(
      tokens.map(async (fcmToken) => {
        const result = await sendFcm(fcmToken, { title, body, url, tag });
        if (result === 'unregistered') {
          await admin.from('partner_push_devices').delete().eq('fcm_token', fcmToken);
        }
        return result;
      }),
    );
    appSent = results.filter((r) => r === 'sent').length;
  }

  console.info('[client-push/shop-alert]', a.id, { event, web: `${webSent}/${subs.length}`, app: `${appSent}/${tokens.length}` });
  return NextResponse.json({ ok: true, sent: { web: webSent, app: appSent } });
}
