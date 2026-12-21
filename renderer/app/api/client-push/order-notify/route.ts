import { NextRequest, NextResponse } from 'next/server';
import { safeEqual } from '@/lib/safe-equal';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import { sendFcm, isFcmConfigured } from '@/lib/fcm';

export const runtime = 'nodejs';

/**
 * Notification d'une COMMANDE (public.orders) à l'app « ELM Boutique » — migration 183.
 * Appelée uniquement par le trigger trg_orders_client_notify (pg_net), avec le même
 * secret que les ordres de service (CLIENT_PUSH_WEBHOOK_SECRET).
 *
 * L'étape, le texte et le lien sont déduits de la commande lue en base — jamais du
 * corps de la requête. Chaque étape n'est envoyée qu'une fois (claim_order_notification).
 * `event: 'delivery_fee'` (migration 217) : la boutique a fixé les frais de livraison, un
 * message par changement. Migration 218 : `delivery_failed` (un message par tentative) et
 * `arriving` (« J'arrive », un par départ). Migration 251 : `problem` (réponse de la
 * boutique ou d'ELM au problème signalé, un message par réponse).
 * Destinataires : le téléphone qui a passé la commande en ligne
 * (client_order_push_devices) et les appareils liés au comptoir pour ce numéro
 * (client_app_order_push_targets).
 */

type OrderRow = {
  id: string;
  status: string;
  source: string;
  delivery_type: string | null;
  delivery_status: string | null;
  total: number;
  businesses: { name: string; currency: string | null } | null;
};

type Step = { state: string; title: string; body: string };

function formatAmount(amount: number, currency: string | null): string {
  const code = currency || 'XOF';
  try {
    return new Intl.NumberFormat('fr-FR', { style: 'currency', currency: code, maximumFractionDigits: 0 })
      .format(amount)
      .replace(/ /g, ' ');
  } catch {
    return `${Math.round(amount)} ${code}`;
  }
}

/** Étape actuelle de la commande, du point de vue du client (null : rien à dire) */
function orderStep(order: OrderRow): Step | null {
  const biz = order.businesses?.name || 'la boutique';
  const online = order.source === 'boutique';
  const delivery = order.delivery_type === 'delivery';

  if (order.status === 'cancelled') {
    return { state: 'cancelled', title: '❌ Commande annulée', body: `Votre commande chez ${biz} a été annulée. Contactez la boutique pour toute question.` };
  }
  if (order.status === 'refunded') {
    return { state: 'refunded', title: '↩️ Commande remboursée', body: `Votre commande chez ${biz} a été remboursée.` };
  }
  if (order.delivery_status === 'delivered' && (online || order.status === 'paid')) {
    return delivery
      ? { state: 'delivered', title: '🚚 Commande livrée', body: `Votre commande ${biz} a été livrée. Merci !` }
      : { state: 'delivered', title: '✅ Commande remise', body: `Vous avez récupéré votre commande chez ${biz}. Merci !` };
  }
  // Livraison démarrée (migration 204) : le livreur est en route
  if (order.delivery_status === 'out_for_delivery') {
    return {
      state: 'out_for_delivery',
      title: '🛵 Commande en route',
      body: `Votre commande ${biz} est en cours de livraison. Le livreur arrive bientôt.`,
    };
  }
  if (order.delivery_status === 'picking') {
    return {
      state: 'picking',
      title: '📦 Commande en préparation',
      body: delivery
        ? `${biz} prépare votre commande pour la livraison.`
        : `${biz} prépare votre commande. Vous serez prévenu quand elle sera remise.`,
    };
  }
  if (order.status === 'paid') {
    const amount = formatAmount(Number(order.total) || 0, order.businesses?.currency ?? null);
    return online
      ? { state: 'paid', title: '💰 Paiement reçu', body: `${biz} a bien reçu votre paiement de ${amount}.` }
      : { state: 'paid', title: '🧾 Achat enregistré', body: `Merci pour votre achat de ${amount} chez ${biz}. Détail dans l’app.` };
  }
  return null;
}

/**
 * Code de livraison (migration 213) : rappelé au départ du livreur — c'est aussi le
 * seul moyen de le voir sur une ancienne version de l'app. Livrée sans lui : le
 * client est prévenu. Migration absente ou commande sans code : rien de plus.
 */
async function deliveryCodeText(
  admin: ReturnType<typeof getSupabaseAdmin>, orderId: string, state: string,
): Promise<string> {
  const step = state.split(':')[0];
  if (step !== 'out_for_delivery' && step !== 'arriving' && step !== 'delivered') return '';
  const { data } = await admin
    .from('order_delivery_codes' as never).select('code, outcome').eq('order_id', orderId).maybeSingle();
  const row = data as { code: string; outcome: string | null } | null;
  if (!row) return '';
  if (step !== 'delivered') {
    return ` Votre code de livraison : ${row.code}, à lui donner une fois la commande en main.`;
  }
  return row.outcome === 'no_code'
    ? ' Elle a été remise sans votre code : si vous ne l’avez pas reçue, contactez la boutique.'
    : '';
}

/** Frais de livraison fixés ou baissés par la boutique, commande pas encore payée (migration 217) */
async function deliveryFeeStep(admin: ReturnType<typeof getSupabaseAdmin>, order: OrderRow): Promise<Step | null> {
  if (order.status !== 'pending') return null;
  const { data } = await admin
    .from('orders').select('delivery_fee, delivery_fee_set_at').eq('id', order.id).maybeSingle();
  if (!data?.delivery_fee_set_at) return null;
  const biz = order.businesses?.name || 'la boutique';
  const currency = order.businesses?.currency ?? null;
  const fee = Number(data.delivery_fee) || 0;
  return {
    state: `delivery_fee:${data.delivery_fee_set_at}`,
    title: fee > 0 ? '🚚 Frais de livraison fixés' : '🎁 Livraison offerte',
    body: `${fee > 0 ? `Livraison ${biz} : ${formatAmount(fee, currency)}.` : `${biz} vous offre la livraison.`} `
      + `Total de votre commande : ${formatAmount(Number(order.total) || 0, currency)}.`,
  };
}

const FAILED_TEXT: Record<string, string> = {
  absent:      'Le livreur ne vous a pas trouvé à l’adresse indiquée.',
  unreachable: 'Le livreur n’a pas réussi à vous joindre.',
  address:     'Le livreur n’a pas trouvé votre adresse.',
  refused:     'Le livreur indique que la commande a été refusée.',
  postponed:   'Votre livraison est reportée à un autre moment.',
};

/** Livraison non aboutie (migration 218), tant qu'elle n'est pas repartie */
async function deliveryFailedStep(admin: ReturnType<typeof getSupabaseAdmin>, order: OrderRow): Promise<Step | null> {
  if (order.status !== 'pending' && order.status !== 'paid') return null;
  const { data } = await admin
    .from('orders').select('delivery_failed_at, delivery_failed_reason').eq('id', order.id).maybeSingle();
  if (!data?.delivery_failed_at) return null;
  return {
    state: `delivery_failed:${data.delivery_failed_at}`,
    title: '📦 Livraison non aboutie',
    body: `${FAILED_TEXT[data.delivery_failed_reason ?? ''] ?? 'Le livreur n’a pas pu vous remettre la commande.'} `
      + `Contactez ${order.businesses?.name || 'la boutique'} pour convenir d’un autre passage.`,
  };
}

/** « J'arrive » (migration 218) : montant à préparer, sauf si les frais restent à fixer */
async function arrivingStep(admin: ReturnType<typeof getSupabaseAdmin>, order: OrderRow): Promise<Step | null> {
  if (order.delivery_status !== 'out_for_delivery' || (order.status !== 'pending' && order.status !== 'paid')) return null;
  const { data } = await admin
    .from('orders').select('delivery_arriving_at, amount_paid, delivery_fee_open, delivery_fee_set_at').eq('id', order.id).maybeSingle();
  if (!data?.delivery_arriving_at) return null;
  const due = Number(order.total) - Number(data.amount_paid ?? 0);
  const feeToSet = data.delivery_fee_open && !data.delivery_fee_set_at;
  const toPay = order.status === 'pending' && due > 0.01 && !feeToSet
    ? ` Préparez ${formatAmount(due, order.businesses?.currency ?? null)}.` : '';
  return {
    state: `arriving:${data.delivery_arriving_at}`,
    title: '🛵 Le livreur arrive',
    body: `Votre commande ${order.businesses?.name || ''} est presque là.`.replace('  ', ' ') + toPay,
  };
}

const PROBLEM_ANSWER_TEXT: Record<string, string> = {
  resolved:  'indique que votre problème est réglé.',
  redeliver: 'relance votre livraison.',
  refunded:  'indique vous avoir remboursé.',
};

/** Réponse au problème signalé par le client (migration 251) */
async function problemStep(admin: ReturnType<typeof getSupabaseAdmin>, order: OrderRow): Promise<Step | null> {
  const { data } = await admin
    .from('order_problems' as never).select('status, shop_answer, answered_at, elm_message, closed_at')
    .eq('order_id', order.id).order('created_at', { ascending: false }).limit(1).maybeSingle();
  const p = data as {
    status: string; shop_answer: string | null; answered_at: string | null;
    elm_message: string | null; closed_at: string | null;
  } | null;
  const biz = order.businesses?.name || 'La boutique';
  if (p?.status === 'answered') {
    return {
      state: `problem:${p.answered_at}`,
      title: '💬 La boutique vous a répondu',
      body: `${biz} ${PROBLEM_ANSWER_TEXT[p.shop_answer ?? ''] ?? 'a répondu à votre problème.'} Dites-nous dans l’app si c’est bon pour vous.`,
    };
  }
  if (p?.status === 'closed') {
    const message = p.elm_message ?? '';
    return {
      state: `problem:${p.closed_at}`,
      title: `Votre commande ${biz} : réponse d’ELM`,
      body: message.length > 160 ? `${message.slice(0, 157)}…` : message,
    };
  }
  return null;
}

/** Nouveau départ après une tentative sans succès : « en route » est renvoyé */
async function departureState(admin: ReturnType<typeof getSupabaseAdmin>, orderId: string): Promise<string> {
  const { data } = await admin.from('orders').select('delivery_failed_count').eq('id', orderId).maybeSingle();
  const failed = data?.delivery_failed_count ?? 0;
  return failed > 0 ? `out_for_delivery:${failed}` : 'out_for_delivery';
}

function isWebhookCall(req: NextRequest): boolean {
  const expected = process.env.CLIENT_PUSH_WEBHOOK_SECRET;
  const given = req.headers.get('x-webhook-secret');
  return !!expected && !!given && safeEqual(given, expected);
}

export async function POST(req: NextRequest) {
  if (!isWebhookCall(req)) return NextResponse.json({ error: 'Non autorisé' }, { status: 403 });
  const { orderId, event } = await req.json().catch(() => ({}));
  if (!orderId) return NextResponse.json({ error: 'Missing params' }, { status: 400 });

  const admin = getSupabaseAdmin();
  const { data: row } = await admin
    .from('orders')
    .select('id, status, source, delivery_type, delivery_status, total, businesses(name, currency)')
    .eq('id', orderId)
    .maybeSingle();
  if (!row) return NextResponse.json({ error: 'Commande introuvable' }, { status: 404 });
  const order = row as unknown as OrderRow;

  const step = event === 'delivery_fee' ? await deliveryFeeStep(admin, order)
    : event === 'delivery_failed' ? await deliveryFailedStep(admin, order)
    : event === 'arriving' ? await arrivingStep(admin, order)
    : event === 'problem' ? await problemStep(admin, order)
    : orderStep(order);
  if (!step) return NextResponse.json({ ok: true, skipped: 'no step' });
  if (step.state === 'out_for_delivery') step.state = await departureState(admin, order.id);
  if (order.delivery_type === 'delivery') step.body += await deliveryCodeText(admin, order.id, step.state);

  const [{ data: ownDevices, error: ownError }, { data: linkedRows, error: linkedError }] = await Promise.all([
    admin.from('client_order_push_devices').select('fcm_token').eq('order_id', order.id),
    admin.rpc('client_app_order_push_targets', { p_order_id: order.id }),
  ]);
  if (ownError || linkedError) {
    console.error('[client-push/order-notify] destinataires illisibles', order.id, ownError ?? linkedError);
    return NextResponse.json({ error: 'Destinataires indisponibles' }, { status: 500 });
  }

  // Un téléphone peut avoir passé la commande ET être lié : une seule notification
  const devices = new Map<string, { own: boolean; linkedIds: string[] }>();
  for (const d of ownDevices ?? []) devices.set(d.fcm_token, { own: true, linkedIds: [] });
  for (const d of (linkedRows ?? []) as Array<{ device_id: string; fcm_token: string }>) {
    const entry = devices.get(d.fcm_token) ?? { own: false, linkedIds: [] };
    entry.linkedIds.push(d.device_id);
    devices.set(d.fcm_token, entry);
  }
  if (!devices.size) return NextResponse.json({ ok: true, skipped: 'no device' });
  if (!isFcmConfigured()) {
    console.error('[client-push/order-notify] FIREBASE_SERVICE_ACCOUNT_JSON absent ou invalide : app non notifiée');
    return NextResponse.json({ ok: true, skipped: 'fcm not configured' });
  }

  // Étape déjà notifiée (deux mises à jour rapprochées, rejeu de pg_net) : rien
  const { data: claimed, error: claimError } = await admin.rpc('claim_order_notification', {
    p_order_id: order.id,
    p_state: step.state,
  });
  if (claimError) {
    console.error('[client-push/order-notify] étape non réservée', order.id, claimError);
    return NextResponse.json({ error: 'Indisponible' }, { status: 500 });
  }
  if (!claimed) return NextResponse.json({ ok: true, skipped: 'already sent' });

  // L'app ouvre « Mon espace › Commandes » (lien interne, jamais ouvert par le navigateur)
  const site = (process.env.NEXT_PUBLIC_SITE_URL || 'https://www.elm-app.click').replace(/\/$/, '');
  // Jeton du client : table privée, jamais lisible par la boutique (migration 220)
  const { data: access } = await admin
    .from('order_client_tokens').select('token').eq('order_id', order.id).maybeSingle();
  const ref = access?.token ?? order.id;
  const url = `${site}/mon-espace/commandes?commande=${encodeURIComponent(ref)}`;
  const tag = `order-${order.id}`;

  const results = await Promise.all(
    [...devices].map(async ([fcmToken, device]) => {
      const { data: badge, error: badgeError } = await admin.rpc('app_push_badge_increment', {
        p_fcm_token: fcmToken,
        p_tag: tag,
      });
      if (badgeError) console.warn('[client-push/order-notify] pastille non calculée', badgeError.message);
      const result = await sendFcm(fcmToken, { title: step.title, body: step.body, url, tag, badge: badge ?? undefined });
      if (result === 'unregistered') {
        await admin.rpc('app_push_badge_clear', { p_fcm_token: fcmToken });
        if (device.own) await admin.from('client_order_push_devices').delete().eq('fcm_token', fcmToken);
        if (device.linkedIds.length) {
          await admin.from('client_app_devices').update({ fcm_token: null }).in('id', device.linkedIds);
        }
      }
      return result;
    }),
  );

  const sent = results.filter((r) => r === 'sent').length;
  console.info('[client-push/order-notify]', order.id, step.state, { app: `${sent}/${devices.size}` });
  return NextResponse.json({ ok: true, sent });
}
