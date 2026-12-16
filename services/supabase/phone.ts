// Sans import Supabase : utilisable côté serveur (routes /api) comme dans le navigateur.

/** Même règle que `public.normalize_phone` (SQL) : chiffres seuls, sans 00, +221 pour 9 chiffres en 7/3. */
export function normalizePhone(phone: string | null | undefined): string | null {
  const d = (phone ?? '').replace(/\D/g, '').replace(/^00/, '');
  if (!d) return null;
  return d.length === 9 && /^[37]/.test(d) ? `221${d}` : d;
}
