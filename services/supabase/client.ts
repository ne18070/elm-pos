import { createClient } from '@supabase/supabase-js';
import type { Database } from './database.types';

const supabaseUrl =
  process.env.NEXT_PUBLIC_SUPABASE_URL ||
  process.env.SUPABASE_URL ||
  'https://placeholder.supabase.co';

const supabaseAnonKey =
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ||
  process.env.SUPABASE_ANON_KEY ||
  'placeholder';

if (supabaseUrl.includes('placeholder') || supabaseAnonKey === 'placeholder') {
  console.error('ERREUR : Supabase URL ou Anon Key manquante !');
}

// Publiques (intégrées au build) : transmises au moteur de synchro Electron,
// qui n'a pas d'autre moyen de joindre Supabase.
export { supabaseUrl, supabaseAnonKey };

// Promise-based mutex that serialises concurrent auth operations without
// ever using the Web Locks `steal` option.  The built-in Supabase lock uses
// steal:true for autoRefreshToken, which races with manual getUser() calls
// and produces "Lock released because another request stole it" errors.
const _lockQueues = new Map<string, Promise<unknown>>();
// eslint-disable-next-line @typescript-eslint/no-explicit-any
function _serialLock(name: string, _acquireTimeout: number, fn: () => Promise<any>): Promise<any> {
  const prev = _lockQueues.get(name) ?? Promise.resolve();
  const next = prev
    .catch(() => {})
    .then(() => fn())
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    .finally(() => { if (_lockQueues.get(name) === next) _lockQueues.delete(name); });
  _lockQueues.set(name, next);
  return next;
}

// Établissement affiché par CET appareil / onglet, envoyé dans l'en-tête
// x-business-id de chaque requête PostgREST. La RLS (get_user_business_id /
// get_user_role, migration 189) le retient si l'utilisateur en est membre : une
// bascule faite ailleurs (app partenaire, autre onglet, caisse) ne vide plus les
// listes ni ne fait refuser les écritures d'ici. Tenu à jour par le store auth.
let requestBusinessId: string | null = null;

export function setRequestBusinessId(id: string | null): void {
  requestBusinessId = id;
}

const businessFetch: typeof fetch = (input, init) => {
  const id = requestBusinessId;
  const isRequest = typeof Request !== 'undefined' && input instanceof Request;
  const url = typeof input === 'string' ? input : isRequest ? (input as Request).url : String(input);
  if (!id || !url.includes('/rest/v1/')) return fetch(input, init);
  const headers = new Headers(init?.headers ?? (isRequest ? (input as Request).headers : undefined));
  headers.set('x-business-id', id);
  return fetch(input, { ...init, headers });
};

export const supabase = createClient<Database>(
  supabaseUrl,
  supabaseAnonKey,
  {
    auth: {
      persistSession: true,
      autoRefreshToken: true,
      detectSessionInUrl: true,
      storage: typeof window !== 'undefined' ? window.localStorage : undefined,
      lock: _serialLock,
    },
    global: {
      fetch: businessFetch,
    },
    realtime: {
      params: {
        eventsPerSecond: 10,
      },
    },
  }
);

export type SupabaseClient = typeof supabase;
