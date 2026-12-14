import { supabase } from './client';

// Notifications envoyées par ELM depuis le backoffice (migration 210).

export type BroadcastAudience = 'all' | 'clients' | 'partners' | 'client' | 'business';
/** promo : seulement aux clients qui ont accepté les offres dans l'app */
export type BroadcastKind = 'info' | 'promo';

export interface Broadcast {
  id:           string;
  audience:     BroadcastAudience;
  target_id:    string | null;
  target_label: string | null;
  kind:         BroadcastKind;
  title:        string;
  body:         string;
  path:         string;
  total:        number;
  sent:         number;
  failed:       number;
  status:       'sending' | 'done' | 'cancelled';
  created_at:   string;
  finished_at:  string | null;
}

export interface BroadcastProgress {
  total:     number;
  sent:      number;
  failed:    number;
  remaining: number;
  status:    Broadcast['status'];
}

export interface BroadcastInput {
  audience: BroadcastAudience;
  kind:     BroadcastKind;
  title:    string;
  body:     string;
  path:     string;
  targetId: string | null;
}

export const BROADCAST_TITLE_MAX = 65;
export const BROADCAST_BODY_MAX = 240;

/** Chemins acceptés par la base (CHECK app_broadcasts.path) */
const PATH_RE = /^(|\/mon-compte|\/mon-espace|\/partenaire|\/(boutique|services)\/[A-Za-z0-9_-]{1,120})$/;

/** Lien de boutique collé (https://www.elm-app.click/boutique/…) → chemin, ou null s'il n'est pas valable */
export function parseShopPath(link: string): string | null {
  const raw = link.trim();
  let path = raw;
  try { path = new URL(raw).pathname; } catch { /* déjà un chemin */ }
  path = path.replace(/\/$/, '');
  return /^\/(boutique|services)\//.test(path) && PATH_RE.test(path) ? path : null;
}

export async function previewBroadcast(
  audience: BroadcastAudience, kind: BroadcastKind, targetId: string | null,
): Promise<{ app: number; web: number }> {
  const { data, error } = await supabase.rpc('admin_broadcast_preview', {
    p_audience: audience, p_kind: kind, p_target: targetId ?? undefined,
  });
  if (error) throw new Error(error.message);
  return data as unknown as { app: number; web: number };
}

export async function createBroadcast(input: BroadcastInput): Promise<string> {
  const { data, error } = await supabase.rpc('admin_broadcast_create', {
    p_audience: input.audience,
    p_kind:     input.kind,
    p_title:    input.title,
    p_body:     input.body,
    p_path:     input.path,
    p_target:   input.targetId ?? undefined,
  });
  if (error) throw new Error(error.message);
  return data;
}

export async function listBroadcasts(): Promise<Broadcast[]> {
  const { data, error } = await supabase
    .from('app_broadcasts').select('*').order('created_at', { ascending: false }).limit(50);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as Broadcast[];
}

export async function cancelBroadcast(id: string): Promise<void> {
  const { error } = await supabase.rpc('admin_broadcast_cancel', { p_id: id });
  if (error) throw new Error(error.message);
}

/**
 * Envoie tout ce qui reste, lot par lot (/api/admin/broadcast). Interrompu (page
 * fermée, réseau), l'envoi reprend là où il en était : un appareil déjà pris en
 * charge n'est jamais renvoyé.
 */
export async function runBroadcast(id: string, onProgress: (p: BroadcastProgress) => void): Promise<BroadcastProgress> {
  for (;;) {
    const { data: { session } } = await supabase.auth.getSession();
    const res = await fetch('/api/admin/broadcast', {
      method:  'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session?.access_token ?? ''}` },
      body:    JSON.stringify({ id }),
    });
    const body = await res.json().catch(() => ({ error: `HTTP ${res.status}` }));
    if (!res.ok) throw new Error(body.error ?? 'Envoi interrompu');
    const progress = body.progress as BroadcastProgress;
    onProgress(progress);
    if (progress.status !== 'sending') return progress;
    // Tout un lot refusé : panne du service de notifications, inutile de brûler le reste
    if (body.batch.size >= 10 && body.batch.sent === 0) {
      throw new Error('Le service de notifications refuse les envois. Vérifiez la configuration Firebase, puis reprenez.');
    }
  }
}
