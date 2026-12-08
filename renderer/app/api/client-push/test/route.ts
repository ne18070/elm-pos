import { NextRequest, NextResponse } from 'next/server';
import { isFcmConfigured, sendFcm } from '@/lib/fcm';

export const runtime = 'nodejs';

/** Un test par jeton toutes les 30 s (par instance : limite au mieux, contre le spam d'un appareil) */
const COOLDOWN_MS = 30_000;
const lastSent = new Map<string, number>();

/** Laisse le temps de quitter l'app : on vérifie alors l'arrivée en arrière-plan */
const MAX_DELAY_S = 5;

/**
 * Notification de test vers un appareil de l'app « ELM Boutique » (écran Notifications).
 * Message fixe envoyé au seul jeton FCM fourni — que l'appareil lui-même connaît.
 * Répond la cause exacte, affichée par l'app comme diagnostic.
 */
export async function POST(req: NextRequest) {
  const { token, delay } = await req.json().catch(() => ({}));
  if (typeof token !== 'string' || token.length < 20 || token.length > 4096) {
    return NextResponse.json({ result: 'invalid' }, { status: 400 });
  }
  if (!isFcmConfigured()) return NextResponse.json({ result: 'not_configured' }, { status: 503 });

  const now = Date.now();
  if (now - (lastSent.get(token) ?? 0) < COOLDOWN_MS) {
    return NextResponse.json({ result: 'too_soon' }, { status: 429 });
  }
  lastSent.set(token, now);
  if (lastSent.size > 5000) lastSent.clear();

  const seconds = Math.min(Math.max(Number(delay) || 0, 0), MAX_DELAY_S);
  if (seconds > 0) await new Promise((resolve) => setTimeout(resolve, seconds * 1000));

  const result = await sendFcm(token, {
    title: 'Notifications activées ✅',
    body: 'Ce téléphone recevra le suivi de vos commandes, demandes et rendez-vous.',
    url: '',
    tag: 'elm-test',
    kind: 'test',
  });
  return NextResponse.json({ result }, { status: result === 'sent' ? 200 : 502 });
}
