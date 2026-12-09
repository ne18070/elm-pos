import type { IpcMain, BrowserWindow } from 'electron';
import { net } from 'electron';
import type { SupabaseClient } from '@supabase/supabase-js';
import type { IpcResponse } from '../../types';
import {
  enqueueSync,
  getPendingSyncItems,
  markSynced,
  markFailed,
  postponeSync,
  getSyncStats,
  type SyncRow,
} from '../store/local-db';

// ─── État interne ─────────────────────────────────────────────────────────────

let syncInProgress = false;
let mainWindow: BrowserWindow | null = null;
let fallbackTimer: ReturnType<typeof setTimeout> | null = null;

const FALLBACK_INTERVAL_MS = 60_000; // 1 min si event-driven ne déclenche pas

// ─── Identifiants ─────────────────────────────────────────────────────────────
// Le main n'embarque AUCUNE clé (ni service role, ni .env — absents d'une app
// installée). Le renderer lui transmet l'URL et la clé anon (publiques) et le
// jeton d'accès de l'utilisateur connecté : la file est rejouée en son nom, avec
// la RLS et les contrôles de create_order, comme une vente en ligne.
// Le main ne rafraîchit jamais le jeton (le refresh token tourne côté renderer,
// le partager casserait sa rotation) : il attend le suivant (TOKEN_REFRESHED).

interface SyncAuth {
  url:         string;
  anonKey:     string;
  accessToken: string;
}

let syncAuth: SyncAuth | null = null;
let cachedClient: { token: string; client: SupabaseClient } | null = null;

/** Un jeton qui expire dans moins de 30 s est considéré comme expiré. */
const TOKEN_MARGIN_MS = 30_000;

function parseSyncAuth(value: unknown): SyncAuth | null {
  if (!value || typeof value !== 'object') return null;
  const { url, anonKey, accessToken } = value as Record<string, unknown>;
  if (typeof url !== 'string' || !url || typeof anonKey !== 'string' || !anonKey
      || typeof accessToken !== 'string' || !accessToken) return null;
  return { url, anonKey, accessToken };
}

/** Échéance du jeton (ms), lue dans le JWT ; null si illisible. */
function tokenExpiresAt(token: string): number | null {
  try {
    const payload = JSON.parse(
      Buffer.from(token.split('.')[1] ?? '', 'base64url').toString('utf8'),
    ) as { exp?: unknown };
    return typeof payload.exp === 'number' ? payload.exp * 1000 : null;
  } catch {
    return null;
  }
}

/** Identifiants utilisables maintenant, ou null (déconnecté / jeton expiré). */
function usableAuth(): SyncAuth | null {
  if (!syncAuth) return null;
  const exp = tokenExpiresAt(syncAuth.accessToken);
  return exp === null || exp - TOKEN_MARGIN_MS > Date.now() ? syncAuth : null;
}

async function getClient(auth: SyncAuth): Promise<SupabaseClient> {
  if (cachedClient?.token === auth.accessToken) return cachedClient.client;
  const { createClient } = await import('@supabase/supabase-js');
  const client = createClient(auth.url, auth.anonKey, {
    global: { headers: { Authorization: `Bearer ${auth.accessToken}` } },
    auth:   { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });
  cachedClient = { token: auth.accessToken, client };
  return client;
}

// ─── IPC Handlers ─────────────────────────────────────────────────────────────

export function registerSyncHandlers(ipcMain: IpcMain): void {
  // Session courante du renderer (null = déconnexion : la file attend).
  ipcMain.handle('sync:set-auth', (event, auth: unknown): IpcResponse => {
    // Seule la fenêtre principale fait foi (l'écran client charge aussi l'app).
    if (mainWindow && !mainWindow.isDestroyed() && event.sender !== mainWindow.webContents) {
      return { success: false, error: 'Fenêtre non autorisée' };
    }
    syncAuth = parseSyncAuth(auth);
    if (!syncAuth) cachedClient = null;
    triggerSync();
    return { success: true };
  });

  ipcMain.handle('sync:status', (): IpcResponse => {
    try {
      const stats = getSyncStats();
      return {
        success: true,
        data: { ...stats, syncing: syncInProgress },
      };
    } catch (error) {
      return { success: false, error: String(error) };
    }
  });

  ipcMain.handle(
    'sync:queue:add',
    (_event, { operation, payload }: { operation: string; payload: unknown }): IpcResponse => {
      try {
        const id = enqueueSync(operation, payload);
        // Tenter une sync immédiate si on est en ligne
        triggerSync();
        return { success: true, data: { id } };
      } catch (error) {
        return { success: false, error: String(error) };
      }
    }
  );

  ipcMain.handle('sync:queue:flush', async (): Promise<IpcResponse> => {
    try {
      const result = await runSync();
      return { success: true, data: result };
    } catch (error) {
      return { success: false, error: String(error) };
    }
  });

  ipcMain.handle('sync:retry-failed', async (): Promise<IpcResponse> => {
    try {
      // Remettre les items "failed" en "pending" pour re-tentative manuelle
      const { getLocalDb } = await import('../store/local-db');
      getLocalDb()
        .prepare(`UPDATE sync_queue SET status = 'pending', next_retry = NULL WHERE status = 'failed'`)
        .run();
      const result = await runSync();
      return { success: true, data: result };
    } catch (error) {
      return { success: false, error: String(error) };
    }
  });
}

// ─── Démarrage ────────────────────────────────────────────────────────────────

export function startSyncEngine(win: BrowserWindow): void {
  mainWindow = win;

  // Écouter les événements réseau d'Electron (event-driven)
  net.fetch('https://dns.google/resolve?name=supabase.com', { method: 'HEAD' })
    .then(() => triggerSync())
    .catch(() => {/* hors ligne au démarrage, OK */});

  // Fallback : vérification périodique si l'event réseau ne se déclenche pas
  scheduleFallback();
}

/** Déclenché quand la connexion réseau revient (via Electron net) */
export function onNetworkOnline(): void {
  notify('sync:online', {});
  triggerSync();
}

// ─── Sync core ────────────────────────────────────────────────────────────────

/** Lance une sync si pas déjà en cours, sans bloquer */
export function triggerSync(): void {
  if (syncInProgress) return;
  if (!isOnline()) return;
  runSync().catch(console.error);
}

async function runSync(): Promise<{ processed: number; failed: number }> {
  if (syncInProgress) return { processed: 0, failed: 0 };
  // Personne de connecté, ou jeton expiré en attendant son rafraîchissement :
  // la file attend le prochain jeton du renderer, sans consommer de tentative.
  if (!usableAuth()) return { processed: 0, failed: 0 };
  syncInProgress = true;
  notify('sync:started', {});

  let processed = 0;
  let failed = 0;

  try {
    for (const item of getPendingSyncItems()) {
      const auth = usableAuth();
      if (!auth) break; // déconnexion ou expiration en cours de route
      try {
        await processItem(item, auth);
        markSynced(item.id);
        processed++;
      } catch (error) {
        const thrownNetwork = error instanceof TypeError
          && /fetch|network/i.test(error.message);
        if (error instanceof TransientSyncError || thrownNetwork) {
          // Réseau / serveur indisponible : ne pas brûler les tentatives, et
          // inutile d'essayer les éléments suivants maintenant.
          postponeSync(item.id, String(error));
          break;
        }
        const newAttempts = item.attempts + 1;
        markFailed(item.id, String(error), newAttempts);
        failed++;
      }
    }
  } finally {
    // Sinon une exception SQLite laissait la synchro bloquée jusqu'au redémarrage
    syncInProgress = false;
  }

  const stats = getSyncStats();
  notify('sync:complete', { processed, failed, stats });

  // Si des items sont encore en pending (next_retry dans le futur), planifier
  if (stats.pending > 0) {
    scheduleFallback(10_000); // re-tenter dans 10s
  }

  return { processed, failed };
}

/** Échec qui ne dit rien de l'élément lui-même : à rejouer plus tard tel quel. */
class TransientSyncError extends Error {}

interface SupabaseLikeError { message: string; code?: string | null; status?: number }

/**
 * Erreur Supabase → exception. Une erreur MÉTIER (RAISE EXCEPTION, contrainte)
 * porte un code SQLSTATE ; une panne réseau arrive sans code (« fetch failed »),
 * un jeton expiré en PGRST301 / 401, un serveur en panne en 5xx.
 */
function toSyncError(error: SupabaseLikeError, status?: number): Error {
  const code = error.code ?? '';
  const httpStatus = status ?? error.status;
  const transient =
    (code === '' && !httpStatus)   // aucune réponse HTTP : réseau
    || code === 'PGRST301'
    || httpStatus === 401
    || (typeof httpStatus === 'number' && httpStatus >= 500 && httpStatus !== 501)
    || /fetch failed|failed to fetch|network|ECONNRE|ETIMEDOUT|ENOTFOUND|EAI_AGAIN|socket hang up/i.test(error.message);
  return transient ? new TransientSyncError(error.message) : new Error(error.message);
}

async function processItem(item: SyncRow, auth: SyncAuth): Promise<void> {
  const supabase = await getClient(auth);

  const payload = JSON.parse(item.payload) as Record<string, unknown>;

  // Établissement de l'élément (en-tête x-business-id, migration 189) : la RLS le
  // retient si l'utilisateur en est membre, même si son profil (users.business_id)
  // a été basculé ailleurs depuis — app partenaire, autre poste, onglet web.
  const businessId = typeof payload.business_id === 'string' ? payload.business_id : '';
  const scoped = <T extends { setHeader(name: string, value: string): T }>(builder: T): T =>
    businessId ? builder.setHeader('x-business-id', businessId) : builder;

  switch (item.operation) {
    case 'create_order': {
      const { error, status } = await scoped(supabase.rpc('create_order', { order_data: payload }));
      if (error) throw toSyncError(error, status);
      break;
    }
    case 'update_order': {
      const { id, ...data } = payload;
      const { error, status } = await scoped(supabase
        .from('orders')
        .update(data)
        .eq('id', id as string));
      if (error) throw toSyncError(error, status);
      break;
    }
    case 'create_payment': {
      const { error, status } = await scoped(supabase.from('payments').insert(payload));
      if (error) throw toSyncError(error, status);
      break;
    }
    default:
      throw new Error(`Opération inconnue : ${item.operation}`);
  }
}

// ─── Utilitaires ──────────────────────────────────────────────────────────────

function isOnline(): boolean {
  return net.isOnline();
}

function notify(channel: string, data: unknown): void {
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send(channel, data);
  }
}

function scheduleFallback(ms = FALLBACK_INTERVAL_MS): void {
  if (fallbackTimer) clearTimeout(fallbackTimer);
  fallbackTimer = setTimeout(() => {
    fallbackTimer = null;
    triggerSync();
    scheduleFallback(); // re-planifier
  }, ms);
}
