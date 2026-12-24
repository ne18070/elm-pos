import { NextRequest, NextResponse } from 'next/server';
import { getSupabaseAdmin } from '@/lib/supabase-admin';
import type { ContractDocument, RequiredContractDocument } from '@services/supabase/contracts';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

/**
 * Contrat ouvert par son lien de signature `/c/<jeton>` (migration 271).
 *
 *   GET                     le contrat, s'il attend une signature ou vient d'être signé
 *   POST upload-document    adresse d'envoi d'une pièce demandée (le fichier va droit au stockage)
 *   POST save-document      rattache la pièce envoyée au contrat
 *   POST sign               enregistre la signature, rend l'adresse d'envoi du PDF
 *   POST save-pdf           rattache le PDF du client au contrat signé
 *
 * Le client n'a pas de compte : le jeton (256 bits) est sa seule preuve, revérifié à
 * chaque appel. Aucune lecture ni écriture directe n'est ouverte aux visiteurs.
 */

type Admin = ReturnType<typeof getSupabaseAdmin>;

interface ContractRow {
  id: string;
  client_name: string;
  start_date: string;
  end_date: string;
  body: string;
  status: string;
  token_expires_at: string;
  signed_at: string | null;
  pdf_url: string | null;
  lessor_signature_image: string | null;
  documents: ContractDocument[] | null;
  required_documents: RequiredContractDocument[] | null;
  updated_at: string;
}

const COLUMNS =
  'id, client_name, start_date, end_date, body, status, token_expires_at, signed_at, pdf_url, ' +
  'lessor_signature_image, documents, required_documents, updated_at';

const BUCKET = 'contracts';
const MAX_SIGNATURE_BYTES = 1024 * 1024;
const PDF_DELAY_MS = 60 * 60 * 1000; // le PDF part juste après la signature

const CLOSED = 'Ce lien de signature n\'est plus valide. Contactez le loueur pour obtenir un nouveau lien.';

class Refusal extends Error {
  constructor(message: string, readonly status = 400) { super(message); }
}

function json(body: unknown, status = 200) {
  return NextResponse.json(body, { status, headers: { 'Cache-Control': 'no-store' } });
}

/** Contrat du lien, tant que le lien est valable ; null sinon */
async function contractOf(admin: Admin, token: string): Promise<ContractRow | null> {
  if (!/^[0-9a-f]{64}$/.test(token)) return null;
  const { data, error } = await admin.from('contracts').select(COLUMNS).eq('token', token).maybeSingle();
  if (error) throw new Error(error.message);
  const contract = data as unknown as ContractRow | null;
  if (!contract || new Date(contract.token_expires_at).getTime() <= Date.now()) return null;
  return contract;
}

function requireOpen(contract: ContractRow | null): ContractRow {
  if (contract?.status === 'signed') throw new Refusal('Ce contrat est déjà signé.', 409);
  if (contract?.status !== 'sent') throw new Refusal(CLOSED, 410);
  return contract;
}

function publicUrl(admin: Admin, path: string): string {
  return admin.storage.from(BUCKET).getPublicUrl(path).data.publicUrl;
}

/** Limite par IP : 60 envois / 10 min */
async function allowed(admin: Admin, req: NextRequest): Promise<boolean> {
  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim();
  if (!ip) return true;
  const { data } = await admin.rpc('check_rate_limit', {
    p_key: `contract_sign:${ip}`, p_max_count: 60, p_window_seconds: 600,
  });
  return data !== false;
}

// --- Étapes -------------------------------------------------------------------

async function uploadDocument(admin: Admin, contract: ContractRow, input: Record<string, unknown>) {
  requiredDocument(contract, input.category);
  const type = String(input.type ?? '');
  if (!/^image\/(?!svg)[\w.+-]+$/.test(type) && type !== 'application/pdf') {
    throw new Refusal('Envoyez une photo ou un fichier PDF.', 415);
  }
  const name = String(input.name ?? '').replace(/[^a-zA-Z0-9._-]/g, '_').slice(-80) || 'document';
  const { data, error } = await admin.storage.from(BUCKET)
    .createSignedUploadUrl(`documents/${contract.id}/${Date.now()}-${name}`);
  if (error) throw new Error(error.message);
  return { path: data.path, uploadToken: data.token };
}

function requiredDocument(contract: ContractRow, category: unknown): RequiredContractDocument {
  const required = (contract.required_documents ?? []).find((doc) => doc.key === category);
  if (!required) throw new Refusal('Cette pièce n\'est pas demandée pour ce contrat.');
  return required;
}

async function saveDocument(admin: Admin, token: string, first: ContractRow, input: Record<string, unknown>) {
  const { key } = requiredDocument(first, input.category);
  const path = String(input.path ?? '');
  const file = path.startsWith(`documents/${first.id}/`) ? path.slice(`documents/${first.id}/`.length) : '';
  if (!/^\d+-[a-zA-Z0-9._-]+$/.test(file)) throw new Refusal('Fichier inconnu.');
  const { data: exists } = await admin.storage.from(BUCKET).exists(path);
  if (!exists) throw new Refusal('Le fichier n\'est pas arrivé. Réessayez.');

  const document: ContractDocument = {
    name: String(input.name ?? '').slice(0, 200) || file,
    url: publicUrl(admin, path),
    type: String(input.type ?? '').slice(0, 100),
    category: key,
    uploaded_at: new Date().toISOString(),
  };

  // La boutique peut ajouter une pièce au même moment : on n'écrit que sur la version lue
  let contract = first;
  for (let attempt = 0; attempt < 3; attempt++) {
    const documents = [...(contract.documents ?? []).filter((doc) => doc.category !== key), document];
    const { data, error } = await admin.from('contracts').update({ documents })
      .eq('id', contract.id).eq('token', token).eq('status', 'sent').eq('updated_at', contract.updated_at)
      .select('id');
    if (error) throw new Error(error.message);
    if (data?.length) return { documents };
    contract = requireOpen(await contractOf(admin, token));
  }
  throw new Refusal('Le contrat vient de changer. Réessayez.', 409);
}

async function sign(admin: Admin, token: string, contract: ContractRow, input: Record<string, unknown>) {
  const sent = new Set((contract.documents ?? []).map((doc) => doc.category));
  if ((contract.required_documents ?? []).some((doc) => !sent.has(doc.key))) {
    throw new Refusal('Veuillez ajouter les documents requis avant de signer.');
  }

  const base64 = /^data:image\/png;base64,([A-Za-z0-9+/]+=*)$/.exec(String(input.signature ?? ''))?.[1];
  const image  = Buffer.from(base64 ?? '', 'base64');
  if (image.length > MAX_SIGNATURE_BYTES || image.subarray(1, 4).toString('latin1') !== 'PNG') {
    throw new Refusal('Signature illisible. Effacez-la et recommencez.');
  }

  // Un nom par envoi : jamais d'écriture sur la signature d'un contrat déjà signé
  const path = `signatures/${token}-${Date.now()}.png`;
  const { error: uploadError } = await admin.storage.from(BUCKET)
    .upload(path, image, { contentType: 'image/png' });
  if (uploadError) throw new Error(uploadError.message);

  // Un contrat modifié par la boutique change de jeton : on ne signe que la version lue
  const { data, error } = await admin.from('contracts')
    .update({ status: 'signed', signed_at: new Date().toISOString(), signature_image: publicUrl(admin, path) })
    .eq('id', contract.id).eq('token', token).eq('status', 'sent')
    .gt('token_expires_at', new Date().toISOString())
    .select('id');
  if (error || !data?.length) {
    await admin.storage.from(BUCKET).remove([path]);
    if (error) throw new Error(error.message);
    throw new Refusal('Ce contrat vient de changer. Rouvrez le lien pour voir où il en est.', 409);
  }

  // Sans remplacement possible : ce PDF ne peut plus être changé par le lien
  const { data: pdf } = await admin.storage.from(BUCKET).createSignedUploadUrl(`pdfs/${token}.pdf`);
  return { pdf: pdf ? { path: pdf.path, uploadToken: pdf.token } : null };
}

async function savePdf(admin: Admin, token: string, contract: ContractRow | null) {
  const recent = !!contract?.signed_at && Date.now() - new Date(contract.signed_at).getTime() < PDF_DELAY_MS;
  if (contract?.status !== 'signed' || !recent) throw new Refusal(CLOSED, 410);
  const path = `pdfs/${token}.pdf`;
  const { data: exists } = await admin.storage.from(BUCKET).exists(path);
  if (!exists) throw new Refusal('Le PDF n\'est pas arrivé.');
  const pdf_url = contract.pdf_url ?? publicUrl(admin, path);
  const { error } = await admin.from('contracts').update({ pdf_url })
    .eq('id', contract.id).eq('status', 'signed').is('pdf_url', null);
  if (error) throw new Error(error.message);
  return { pdf_url };
}

// --- Route --------------------------------------------------------------------

function failure(e: unknown) {
  if (e instanceof Refusal) return json({ error: e.message }, e.status);
  console.error('[contracts]', e instanceof Error ? e.message : e);
  return json({ error: 'Service momentanément indisponible. Réessayez.' }, 500);
}

export async function GET(_req: NextRequest, { params }: { params: { token: string } }) {
  try {
    const contract = await contractOf(getSupabaseAdmin(), params.token);
    if (!contract || !['sent', 'signed'].includes(contract.status)) return json({ contract: null });
    const { updated_at: _updatedAt, ...visible } = contract;
    return json({ contract: visible });
  } catch (e) {
    return failure(e);
  }
}

export async function POST(req: NextRequest, { params }: { params: { token: string } }) {
  try {
    const input = await req.json().catch(() => null) as Record<string, unknown> | null;
    if (!input) return json({ error: 'Demande illisible.' }, 400);
    const admin = getSupabaseAdmin();
    if (!(await allowed(admin, req))) return json({ error: 'Trop d\'essais. Patientez quelques minutes.' }, 429);

    const contract = await contractOf(admin, params.token);
    switch (input.action) {
      case 'upload-document': return json(await uploadDocument(admin, requireOpen(contract), input));
      case 'save-document':   return json(await saveDocument(admin, params.token, requireOpen(contract), input));
      case 'sign':            return json(await sign(admin, params.token, requireOpen(contract), input));
      case 'save-pdf':        return json(await savePdf(admin, params.token, contract));
      default:                return json({ error: 'Action inconnue.' }, 400);
    }
  } catch (e) {
    return failure(e);
  }
}
