import { NextRequest, NextResponse } from 'next/server';
import { safeEqual } from '@/lib/safe-equal';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import { sendFcm, isFcmConfigured } from '@/lib/fcm';

export const runtime = 'nodejs';

/**
 * Réponse d'une boutique à une demande de rendez-vous (migration 185) → notification
 * au téléphone qui l'a demandée. Appelée uniquement par le trigger
 * trg_appointments_notify (pg_net, secret CLIENT_PUSH_WEBHOOK_SECRET). Texte et lien
 * sont déduits du rendez-vous lu en base.
 */

type AppointmentRow = {
  id: string;
  token: string;
  status: string;
  scheduled_at: string | null;
  service_name: string | null;
  shop_message: string | null;
  businesses: { name: string } | null;
};

function isWebhookCall(req: NextRequest): boolean {
  const expected = process.env.CLIENT_PUSH_WEBHOOK_SECRET;
  const given = req.headers.get('x-webhook-secret');
  return !!expected && !!given && safeEqual(given, expected);
}

/** « mardi 3 décembre à 14:30 », heure de Dakar (pays des boutiques ELM) */
function formatWhen(iso: string): string {
  const date = new Date(iso);
  const day = new Intl.DateTimeFormat('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', timeZone: 'Africa/Dakar' }).format(date);
  const time = new Intl.DateTimeFormat('fr-FR', { hour: '2-digit', minute: '2-digit', timeZone: 'Africa/Dakar' }).format(date);
  return `${day} à ${time}`;
}

function message(a: AppointmentRow): { title: string; body: string } | null {
  const biz = a.businesses?.name || 'L’établissement';
  const what = a.service_name ? ` (${a.service_name})` : '';
  const note = a.shop_message ? ` « ${a.shop_message} »` : '';
  switch (a.status) {
    case 'confirmed':
      return a.scheduled_at
        ? { title: '📅 Rendez-vous confirmé', body: `${biz} vous attend ${formatWhen(a.scheduled_at)}${what}.${note}` }
        : null;
    case 'proposed':
      return a.scheduled_at
        ? { title: '🕑 Autre horaire proposé', body: `${biz} vous propose ${formatWhen(a.scheduled_at)}${what}. Acceptez-le dans l’app.${note}` }
        : null;
    case 'declined':
      return { title: '❌ Rendez-vous non disponible', body: `${biz} ne peut pas vous recevoir à ce moment${what}.${note}` };
    default:
      return null;
  }
}

export async function POST(req: NextRequest) {
  if (!isWebhookCall(req)) return NextResponse.json({ error: 'Non autorisé' }, { status: 403 });
  const { appointmentId } = await req.json().catch(() => ({}));
  if (!appointmentId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });

  const admin = getSupabaseAdmin();
  const { data: row } = await admin
    .from('appointments')
    .select('id, token, status, scheduled_at, service_name, shop_message, businesses(name)')
    .eq('id', appointmentId)
    .maybeSingle();
  if (!row) return NextResponse.json({ error: 'Rendez-vous introuvable' }, { status: 404 });
  const appointment = row as unknown as AppointmentRow;

  const notif = message(appointment);
  if (!notif) return NextResponse.json({ ok: true, skipped: 'no message' });

  const { data: devices, error } = await admin
    .from('appointment_push_devices')
    .select('fcm_token')
    .eq('appointment_id', appointment.id);
  if (error) {
    console.error('[client-push/appointment-notify] destinataires illisibles', appointment.id, error);
    return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
  }
  if (!devices?.length) return NextResponse.json({ ok: true, skipped: 'no device' });
  if (!isFcmConfigured()) {
    console.error('[client-push/appointment-notify] FIREBASE_SERVICE_ACCOUNT_JSON absent ou invalide');
    return NextResponse.json({ ok: true, skipped: 'fcm not configured' });
  }

  const site = (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
  const url = `${site}/mon-espace/services?rdv=${encodeURIComponent(appointment.token)}`;
  const tag = `rdv-${appointment.id}`;

  const results = await Promise.all(
    devices.map(async ({ fcm_token: fcmToken }) => {
      const { data: badge } = await admin.rpc('app_push_badge_increment', { p_fcm_token: fcmToken, p_tag: tag });
      const result = await sendFcm(fcmToken, { ...notif, url, tag, badge: badge ?? undefined });
      if (result === 'unregistered') {
        await admin.rpc('app_push_badge_clear', { p_fcm_token: fcmToken });
        await admin.from('appointment_push_devices').delete().eq('fcm_token', fcmToken);
      }
      return result;
    }),
  );
  const sent = results.filter((r) => r === 'sent').length;
  console.info('[client-push/appointment-notify]', appointment.id, appointment.status, { app: `${sent}/${devices.length}` });
  return NextResponse.json({ ok: true, sent });
}
