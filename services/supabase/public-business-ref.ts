import { supabasePublic as supabase } from './public-client';

export function slugifyBusinessName(name: string): string {
  return name
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

export function buildPublicBusinessRef(name: string, publicSlug?: string | null): string {
  return publicSlug || slugifyBusinessName(name) || 'business';
}

function isUuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

function normalizeRef(value: string): string {
  return decodeURIComponent(value).trim().replace(/^\/+|\/+$/g, '');
}

export async function findPublicBusinessByRef<T extends { name: string }>(
  businessRef: string,
  select: string,
): Promise<T | null> {
  const hasId = select.split(',').some((col) => col.trim() === 'id');
  const row = await findBusinessRow<T & { id: string }>(businessRef, hasId ? select : `id, ${select}`);
  if (!row) return null;

  // Organisation bloquée depuis le backoffice : l'établissement disparaît des pages
  // publiques. En cas d'erreur de la RPC, la page reste affichée.
  const { data: blocked } = await supabase.rpc('is_business_blocked', { p_business_id: row.id });
  return blocked ? null : row;
}

/**
 * Comme findPublicBusinessByRef, avec des colonnes récentes en plus (`optional`) :
 * tant que leur migration n'est pas appliquée (« column … does not exist »), la page
 * est relue sans elles au lieu de tomber en erreur. Ex. businesses.description (181).
 * Les donner de la plus ancienne à la plus récente.
 */
export async function findPublicBusinessWithOptional<T extends { name: string }>(
  businessRef: string,
  select: string,
  optional: string[],
): Promise<T | null> {
  if (optional.length === 0) return findPublicBusinessByRef<T>(businessRef, select);
  try {
    return await findPublicBusinessByRef<T>(businessRef, `${select}, ${optional.join(', ')}`);
  } catch (err) {
    if (!(err instanceof Error) || !/column .* does not exist/i.test(err.message)) throw err;
    // La plus récente d'abord : une colonne absente ne fait pas perdre les autres
    return findPublicBusinessWithOptional<T>(businessRef, select, optional.slice(0, -1));
  }
}

async function findBusinessRow<T extends { name: string }>(
  businessRef: string,
  select: string,
): Promise<T | null> {
  const ref = normalizeRef(businessRef);

  if (isUuid(ref)) {
    const { data, error } = await supabase
      .from('businesses')
      .select(select)
      .eq('id', ref)
      .maybeSingle();

    if (error) throw new Error(error.message);
    return (data as T | null) ?? null;
  }

  {
    const { data, error } = await supabase
      .from('businesses')
      .select(select)
      .eq('public_slug', ref)
      .maybeSingle();

    if (error) throw new Error(error.message);
    if (data) return data as T;
  }

  const guess = ref.replace(/-/g, ' ');
  const { data, error } = await supabase
    .from('businesses')
    .select(select)
    .ilike('name', `%${guess}%`);

  if (error) throw new Error(error.message);

  const rows = (data ?? []) as T[];
  return rows.find((row) => slugifyBusinessName(row.name) === ref) ?? null;
}
