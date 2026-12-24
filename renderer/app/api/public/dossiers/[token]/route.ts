import { NextRequest, NextResponse } from 'next/server';
import { getSupabaseAdmin } from '@/lib/supabase-admin';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

/**
 * Dépôt de pièces par le client d'un cabinet, avec le lien `/upload/<jeton>` (migration 272).
 *
 *   GET           nom et logo du cabinet, si le lien est valable
 *   POST upload   adresse d'envoi d'un fichier (il va droit au stockage)
 *   POST save     range le fichier reçu dans le dossier
 *
 * Le client n'a pas de compte : le jeton est sa seule preuve, revérifié à chaque appel.
 * Il dépose, il ne lit rien : ni le dossier, ni les fichiers déjà déposés.
 */

type Admin = ReturnType<typeof getSupabaseAdmin>;

interface Target {
  dossierId: string;
  businessId: string;
  business: { name: string; logo_url: string | null };
  quota: number;
  used: number;
}

const BUCKET = 'dossier-files';
const MAX_FILE_BYTES = 10 * 1024 * 1024; // annoncé sur la page

/** Le type vient de l'extension, jamais du téléphone : pas de page web ni de programme */
const TYPES: Record<string, string> = {
  pdf: 'application/pdf',
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', gif: 'image/gif',
  heic: 'image/heic', heif: 'image/heif',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  odt: 'application/vnd.oasis.opendocument.text',
  ods: 'application/vnd.oasis.opendocument.spreadsheet',
};

const TOO_BIG = 'Fichier trop volumineux (10 Mo maximum).';
const FULL    = 'Le cabinet n\'a plus assez de place pour ce fichier. Contactez-le directement.';

class Refusal extends Error {
  constructor(message: string, readonly status = 400) { super(message); }
}

function json(body: unknown, status = 200) {
  return NextResponse.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
}

/** Dossier du lien ; null si le lien est inconnu, expiré ou n'est pas celui d'un dossier */
async function targetOf(admin: Admin, token: string): Promise<Target | null> {
  if (!/^[0-9a-f]{32,64}$/.test(token)) return null;
  const { data: link, error } = await admin.from('client_tracking_tokens')
    .select('dossier_id').eq('token', token).gt('expires_at', new Date().toISOString()).maybeSingle();
  if (error) throw new Error(error.message);
  if (!link?.dossier_id) return null;

  const { data: dossier, error: dossierError } = await admin.from('dossiers')
    .select('id, business_id').eq('id', link.dossier_id).maybeSingle();
  if (dossierError) throw new Error(dossierError.message);
  if (!dossier) return null;

  const { data: business, error: businessError } = await admin.from('businesses')
    .select('name, logo_url, storage_quota_bytes, storage_used_bytes').eq('id', dossier.business_id).single();
  if (businessError) throw new Error(businessError.message);
  return {
    dossierId: dossier.id,
    businessId: dossier.business_id,
    business: { name: business.name, logo_url: business.logo_url },
    quota: business.storage_quota_bytes ?? 1073741824,
    used: business.storage_used_bytes ?? 0,
  };
}

/** Limite par IP : 120 envois / 10 min (deux appels par fichier) */
async function allowed(admin: Admin, req: NextRequest): Promise<boolean> {
  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim();
  if (!ip) return true;
  const { data } = await admin.rpc('check_rate_limit', {
    p_key: `dossier_upload:${ip}`, p_max_count: 120, p_window_seconds: 600,
  });
  return data !== false;
}

async function upload(admin: Admin, target: Target, input: Record<string, unknown>) {
  const name = String(input.name ?? '');
  const ext  = /\.([a-z0-9]+)$/i.exec(name)?.[1]?.toLowerCase() ?? '';
  if (!TYPES[ext]) {
    throw new Refusal(`« ${name.slice(0, 80)} » : envoyez une photo, un PDF ou un document Word / Excel.`, 415);
  }
  const size = Number(input.size);
  if (!(size > 0)) throw new Refusal('Ce fichier est vide.');
  if (size > MAX_FILE_BYTES) throw new Refusal(TOO_BIG, 413);
  if (target.used + size > target.quota) throw new Refusal(FULL, 413);

  const { data, error } = await admin.storage.from(BUCKET)
    .createSignedUploadUrl(`${target.businessId}/${target.dossierId}/${Date.now()}-${crypto.randomUUID()}.${ext}`);
  if (error) throw new Error(error.message);
  return { path: data.path, uploadToken: data.token, contentType: TYPES[ext] };
}

async function save(admin: Admin, target: Target, input: Record<string, unknown>) {
  const path   = String(input.path ?? '');
  const folder = `${target.businessId}/${target.dossierId}/`;
  const ext    = /^\d+-[0-9a-f-]{36}\.([a-z0-9]+)$/.exec(path.startsWith(folder) ? path.slice(folder.length) : '')?.[1] ?? '';
  if (!TYPES[ext]) throw new Refusal('Fichier inconnu.');

  // La taille réelle, pas celle annoncée avant l'envoi
  const { data: file } = await admin.storage.from(BUCKET).info(path);
  if (!file) throw new Refusal('Le fichier n\'est pas arrivé. Réessayez.');
  const size = Number(file.size ?? 0);
  if (size > MAX_FILE_BYTES || target.used + size > target.quota) {
    await admin.storage.from(BUCKET).remove([path]);
    throw new Refusal(size > MAX_FILE_BYTES ? TOO_BIG : FULL, 413);
  }

  const { error } = await admin.from('dossier_fichiers').insert({
    dossier_id: target.dossierId,
    business_id: target.businessId,
    uploaded_by: null,
    nom: String(input.name ?? '').slice(0, 200) || `document.${ext}`,
    storage_path: path,
    mime_type: TYPES[ext],
    taille_bytes: size,
  });
  // Même fichier déjà rangé (réponse perdue, le téléphone recommence) : rien à refaire
  if (error && error.code !== '23505') {
    await admin.storage.from(BUCKET).remove([path]);
    throw new Error(error.message);
  }
  return { ok: true };
}

function failure(e: unknown) {
  if (e instanceof Refusal) return json({ error: e.message }, e.status);
  console.error('[dossiers]', e instanceof Error ? e.message : e);
  return json({ error: 'Service momentanément indisponible. Réessayez.' }, 500);
}

export async function GET(_req: NextRequest, { params }: { params: { token: string } }) {
  try {
    const admin  = getSupabaseAdmin();
    const target = await targetOf(admin, params.token);
    if (!target) return json({ business: null });
    await admin.rpc('increment_tracking_view', { t: params.token });
    return json({ business: target.business });
  } catch (e) {
    return failure(e);
  }
}

export async function POST(req: NextRequest, { params }: { params: { token: string } }) {
  try {
    const input = await req.json().catch(() => null) as Record<string, unknown> | null;
    if (!input) return json({ error: 'Demande illisible.' }, 400);
    const admin = getSupabaseAdmin();
    if (!(await allowed(admin, req))) return json({ error: 'Trop d\'envois. Patientez quelques minutes.' }, 429);

    const target = await targetOf(admin, params.token);
    if (!target) return json({ error: 'Ce lien de dépôt n\'est plus valable. Contactez votre cabinet.' }, 410);
    if (input.action === 'upload') return json(await upload(admin, target, input));
    if (input.action === 'save')   return json(await save(admin, target, input));
    return json({ error: 'Action inconnue.' }, 400);
  } catch (e) {
    return failure(e);
  }
}
