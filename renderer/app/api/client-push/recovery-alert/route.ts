import { NextRequest, NextResponse } from 'next/server';
import { safeEqual } from '@/lib/safe-equal';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import { sendFcm, isFcmConfigured, type FcmMessage } from '@/lib/fcm';

export const runtime = 'nodejs';

/**
 * Alertes de sécurité du compte client (migration 201), aux téléphones du compte :
 *
 * - `account_recovery` ({ recoveryId }) : un autre téléphone récupère le compte
 *   par SMS. Si ce n'est pas le client (carte SIM détournée, numéro réattribué),
 *   il a le délai de sécurité (24 h ou 72 h) pour l'annuler depuis l'app
 *   (« Mon compte client », lien /mon-compte).
 * - `phone_reassigned` ({ accountIds }) : le numéro de ces comptes a été vérifié
 *   par SMS sur un autre compte ; leurs liaisons boutique sur ce numéro sont
 *   déliées (l'ancien titulaire d'un numéro réattribué ne reçoit plus les
 *   ordres du nouveau).
 * - `signed_out` ({ fcmTokens, reason }) : ces téléphones viennent d'être
 *   déconnectés du compte (récupération par SMS terminée sur un autre téléphone,
 *   ou retour du client par code de secours / clé d'accès). Ils n'existent plus
 *   en base : les jetons sont fournis par la base elle-même.
 *
 * Appelée uniquement par la base (pg_net, secret CLIENT_PUSH_WEBHOOK_SECRET).
 * Les textes sont fixés ici.
 */
function isWebhookCall(req: NextRequest): boolean {
  const expected = process.env.CLIENT_PUSH_WEBHOOK_SECRET;
  const given = req.headers.get('x-webhook-secret');
  return !!expected && !!given && safeEqual(given, expected);
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function POST(req: NextRequest) {
  if (!isWebhookCall(req)) return NextResponse.json({ error: 'Non autorisé' }, { status: 403 });
  const body = (await req.json().catch(() => ({}))) as {
    kind?: string;
    recoveryId?: unknown;
    accountIds?: unknown;
    fcmTokens?: unknown;
    reason?: unknown;
  };

  const admin = getSupabaseAdmin();
  let accountIds: string[];
  let message: FcmMessage;

  if (body.kind === 'signed_out') {
    const tokens = Array.isArray(body.fcmTokens)
      ? body.fcmTokens.filter((t): t is string => typeof t === 'string' && t.length >= 20).slice(0, 20)
      : [];
    if (tokens.length === 0) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    if (!isFcmConfigured()) return NextResponse.json({ ok: true, sent: 0 });
    const signedOut: FcmMessage = {
      title: 'Ce téléphone a été déconnecté de votre compte',
      body:
        body.reason === 'strong_join'
          ? 'Votre compte ELM a été repris avec le code de secours ou la clé d’accès. ' +
            'Si c’est bien votre compte, reconnectez-vous de la même façon.'
          : 'Votre compte ELM a été récupéré par SMS sur un autre téléphone. Si ce n’est pas vous, ' +
            'reprenez-le avec votre code de secours ou votre clé d’accès.',
      url: '/mon-compte',
      tag: 'signed-out',
      kind: 'signed_out',
    };
    let sent = 0;
    for (const token of tokens) {
      if ((await sendFcm(token, signedOut)) === 'sent') sent += 1;
    }
    return NextResponse.json({ ok: true, sent });
  }

  if (body.kind === 'phone_reassigned') {
    accountIds = Array.isArray(body.accountIds)
      ? body.accountIds.filter((id): id is string => typeof id === 'string' && UUID.test(id)).slice(0, 20)
      : [];
    if (accountIds.length === 0) return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    message = {
      title: 'Votre numéro est utilisé sur un autre compte',
      body:
        'Votre numéro a été vérifié par SMS sur un autre téléphone. Vos boutiques liées à ce numéro ' +
        'ne vous envoient plus de suivis. Si vous avez changé de numéro, mettez-le à jour dans l’app.',
      url: '/mon-compte',
      tag: 'phone-reassigned',
      kind: 'phone_reassigned',
    };
  } else {
    // 'account_recovery' (aussi le format sans kind des premiers appels)
    if (typeof body.recoveryId !== 'string') return NextResponse.json({ error: 'Missing params' }, { status: 400 });
    const { data: recovery } = await admin
      .from('client_account_recoveries')
      .select('id, account_id, cancelled_at, available_at, requested_at')
      .eq('id', body.recoveryId)
      .maybeSingle();
    if (!recovery || recovery.cancelled_at) return NextResponse.json({ ok: true, skipped: 'cancelled or gone' });
    accountIds = [recovery.account_id as string];
    const hours = Math.max(
      1,
      Math.round(
        (new Date(recovery.available_at as string).getTime() - new Date(recovery.requested_at as string).getTime()) /
          3_600_000,
      ),
    );
    message = {
      title: '⚠️ Un nouveau téléphone récupère votre compte',
      body:
        'Votre numéro a été vérifié par SMS sur un autre téléphone. Si ce n’est pas vous, ' +
        `ouvrez l’app et touchez « Ce n’est pas moi » dans les ${hours} h.`,
      url: '/mon-compte',
      tag: `recovery-${recovery.id}`,
      kind: 'account_recovery',
    };
  }

  if (!isFcmConfigured()) return NextResponse.json({ ok: true, sent: 0 });

  const { data: devices } = await admin
    .from('client_app_devices')
    .select('id, fcm_token')
    .in('account_id', accountIds)
    .not('fcm_token', 'is', null);

  let sent = 0;
  for (const device of devices ?? []) {
    const token = device.fcm_token as string;
    const result = await sendFcm(token, message);
    if (result === 'sent') sent += 1;
    if (result === 'unregistered') {
      await admin.from('client_app_devices').update({ fcm_token: null }).eq('id', device.id).eq('fcm_token', token);
    }
  }
  return NextResponse.json({ ok: true, sent });
}
