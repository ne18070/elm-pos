import { supabase } from './client';

/**
 * Appel d'une route /api/admin/* avec la session du superadmin (vérifiée par la route).
 * Lève le message du serveur, sinon `fallback`.
 */
export async function adminRequest<T = Record<string, unknown>>(
  path: string,
  { method = 'POST', body, fallback = 'Erreur serveur' }: { method?: string; body?: unknown; fallback?: string } = {},
): Promise<T> {
  const { data: { session } } = await supabase.auth.getSession();
  const res = await fetch(path, {
    method,
    headers: {
      'Content-Type':  'application/json',
      'Authorization': `Bearer ${session?.access_token ?? ''}`,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const result = await res.json().catch(() => ({ error: `HTTP ${res.status}` }));
  if (!res.ok) throw new Error(result?.error ?? fallback);
  return result as T;
}
