import { callTokenRoute, uploadToTarget, type UploadTarget } from './token-route';

/** Dépôt de pièces par le client d'un cabinet, avec le lien `/upload/<jeton>` (migration 272) */

export interface UploadBusiness { name: string; logo_url: string | null }

const route = (token: string) => `/api/public/dossiers/${encodeURIComponent(token)}`;

/** Cabinet du lien ; null si le lien n'est plus valable */
export async function getUploadBusiness(token: string): Promise<UploadBusiness | null> {
  return (await callTokenRoute<{ business: UploadBusiness | null }>(route(token))).business;
}

export async function sendDossierFile(token: string, file: File): Promise<void> {
  const target = await callTokenRoute<UploadTarget & { contentType: string }>(route(token), {
    action: 'upload', name: file.name, size: file.size,
  });
  await uploadToTarget('dossier-files', target, file, target.contentType);
  await callTokenRoute(route(token), { action: 'save', path: target.path, name: file.name });
}
