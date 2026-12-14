import { NextRequest, NextResponse } from 'next/server';
import { requireSuperadmin } from '@/lib/admin-auth';
import { isFcmConfigured, sendFcm } from '@/lib/fcm';

export const runtime = 'nodejs';
export const maxDuration = 60;

/**
 * Envoie UN lot d'une notification ELM créée par admin_broadcast_create (migration
 * 210). Le backoffice rappelle la route jusqu'à ce qu'il ne reste rien. Les
 * destinataires viennent de la file app_broadcast_targets, jamais de l'appelant ;
 * un lot est retiré de la file avant l'envoi (broadcast_claim) : pas de doublon.
 */
const BATCH = 200;
const PARALLEL = 20;

type Target = { channel: 'app' | 'web'; token: string; p256dh: string | null; auth: string | null };
type Result = 'sent' | 'unregistered' | 'error';

const chunks = (list: string[], size = 20): string[][] =>
  Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, (i + 1) * size));

async function webPushSender(payload: string): Promise<(t: Target) => Promise<Result>> {
  if (!process.env.VAPID_PRIVATE_KEY || !process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY) return async () => 'error';
  const webpush = (await import('web-push')).default;
  webpush.setVapidDetails(
    `mailto:${process.env.VAPID_EMAIL ?? 'admin@elm-app.click'}`,
    process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY,
    process.env.VAPID_PRIVATE_KEY,
  );
  return async (t) => {
    try {
      await webpush.sendNotification({ endpoint: t.token, keys: { p256dh: t.p256dh ?? '', auth: t.auth ?? '' } }, payload);
      return 'sent';
    } catch (err) {
      const code = (err as { statusCode?: number }).statusCode;
      return code === 404 || code === 410 ? 'unregistered' : 'error';
    }
  };
}

export async function POST(req: NextRequest) {
  const ctx = await requireSuperadmin(req);
  if ('response' in ctx) return ctx.response;
  const { admin } = ctx;

  const { id } = (await req.json().catch(() => ({}))) as { id?: unknown };
  if (typeof id !== 'string') return NextResponse.json({ error: 'id requis' }, { status: 400 });

  const { data: broadcast, error } = await admin
    .from('app_broadcasts').select('id, title, body, path').eq('id', id).maybeSingle();
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  if (!broadcast) return NextResponse.json({ error: 'Notification introuvable' }, { status: 404 });
  // Avant de prendre un lot : sinon il serait perdu
  if (!isFcmConfigured()) {
    return NextResponse.json({ error: 'Firebase n’est pas configuré (FIREBASE_SERVICE_ACCOUNT_JSON).' }, { status: 503 });
  }

  const { data: claimed, error: claimError } = await admin.rpc('broadcast_claim', { p_id: id, p_limit: BATCH });
  if (claimError) return NextResponse.json({ error: claimError.message }, { status: 500 });
  const targets = (claimed ?? []) as Target[];

  const site = (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
  const path = broadcast.path as string;
  const title = broadcast.title as string;
  const body = broadcast.body as string;
  const tag = `broadcast-${id}`;
  // Dashboard web : /partenaire, /mon-compte et /mon-espace n'existent que dans l'app
  const webUrl = /^\/(boutique|services)\//.test(path) ? path : '/dashboard';
  const sendWeb = targets.some((t) => t.channel === 'web')
    ? await webPushSender(JSON.stringify({ title, body, url: webUrl, tag }))
    : null;

  const gone: Record<Target['channel'], string[]> = { app: [], web: [] };
  let sent = 0;
  for (let i = 0; i < targets.length; i += PARALLEL) {
    const results = await Promise.all(targets.slice(i, i + PARALLEL).map(async (t) => {
      const result: Result = t.channel === 'app'
        ? await sendFcm(t.token, { title, body, url: path ? `${site}${path}` : '', tag, kind: 'broadcast' })
        : await sendWeb!(t);
      if (result === 'unregistered') gone[t.channel].push(t.token);
      return result;
    }));
    sent += results.filter((r) => r === 'sent').length;
  }

  // Appareils disparus (app désinstallée, navigateur désabonné). Par petits paquets :
  // les jetons passent dans l'URL de la requête, limitée en longueur.
  for (const tokens of chunks(gone.app)) {
    await Promise.all([
      admin.from('client_app_devices').update({ fcm_token: null }).in('fcm_token', tokens),
      admin.from('partner_push_devices').delete().in('fcm_token', tokens),
    ]);
  }
  for (const endpoints of chunks(gone.web)) {
    await admin.from('push_subscriptions').delete().in('endpoint', endpoints);
  }

  const { data: progress, error: recordError } = await admin.rpc('broadcast_record', {
    p_id: id, p_sent: sent, p_failed: targets.length - sent,
  });
  if (recordError) return NextResponse.json({ error: recordError.message }, { status: 500 });
  return NextResponse.json({ progress, batch: { size: targets.length, sent } });
}
