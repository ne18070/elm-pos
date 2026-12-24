import { supabasePublic as supabase } from './public-client';
import type { Contract, ContractDocument } from './contracts';

/**
 * Page de signature `/c/<jeton>` : un visiteur ne lit ni la table ni les fichiers des
 * contrats (migration 271), tout passe par la route serveur qui vérifie le jeton.
 */

export type PublicContract = Pick<Contract,
  | 'id' | 'client_name' | 'start_date' | 'end_date' | 'body' | 'status' | 'token_expires_at'
  | 'signed_at' | 'pdf_url' | 'lessor_signature_image' | 'documents' | 'required_documents'>;

interface UploadTarget { path: string; uploadToken: string }

async function call<T>(token: string, body?: Record<string, unknown>): Promise<T> {
  const response = await fetch(`/api/public/contracts/${encodeURIComponent(token)}`, body && {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  }).catch(() => null);
  if (!response) throw new Error('Pas de connexion. Vérifiez votre réseau et réessayez.');
  const result = await response.json().catch(() => null) as (T & { error?: string }) | null;
  if (!response.ok || !result) throw new Error(result?.error ?? 'Service momentanément indisponible. Réessayez.');
  return result;
}

async function upload(target: UploadTarget, file: Blob, contentType: string): Promise<void> {
  const { error } = await supabase.storage.from('contracts')
    .uploadToSignedUrl(target.path, target.uploadToken, file, { contentType });
  if (error) throw new Error('L\'envoi du fichier a échoué. Vérifiez votre réseau et réessayez.');
}

/** Contrat à signer ou déjà signé ; null si le lien n'est plus valable */
export async function getContractByToken(token: string): Promise<PublicContract | null> {
  return (await call<{ contract: PublicContract | null }>(token)).contract;
}

/** Envoie une pièce demandée par le loueur et rend la liste à jour */
export async function sendRequiredDocument(token: string, category: string, file: File): Promise<ContractDocument[]> {
  const info   = { category, name: file.name, type: file.type };
  const target = await call<UploadTarget>(token, { action: 'upload-document', ...info });
  await upload(target, file, file.type);
  const { documents } = await call<{ documents: ContractDocument[] }>(token, { action: 'save-document', path: target.path, ...info });
  return documents;
}

/** Signe le contrat ; rend l'adresse d'envoi du PDF, à passer à sendSignedPdf */
export async function signContract(token: string, signatureDataUrl: string): Promise<UploadTarget | null> {
  return (await call<{ pdf: UploadTarget | null }>(token, { action: 'sign', signature: signatureDataUrl })).pdf;
}

export async function sendSignedPdf(token: string, target: UploadTarget, pdf: Blob): Promise<string> {
  await upload(target, pdf, 'application/pdf');
  return (await call<{ pdf_url: string }>(token, { action: 'save-pdf' })).pdf_url;
}
