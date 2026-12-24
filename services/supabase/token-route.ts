import { supabasePublic } from './public-client';

/**
 * Pages ouvertes par un lien à jeton, sans compte : `/c/<jeton>` et `/upload/<jeton>`.
 * Le visiteur n'atteint ni les tables ni les fichiers ; une route serveur vérifie le
 * jeton et rend, pour chaque fichier, une adresse d'envoi à usage unique.
 */

export interface UploadTarget { path: string; uploadToken: string }

/** GET sans [body], POST sinon. Les refus du serveur sont déjà écrits pour le client. */
export async function callTokenRoute<T>(url: string, body?: Record<string, unknown>): Promise<T> {
  const response = await fetch(url, body && {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  }).catch(() => null);
  if (!response) throw new Error('Pas de connexion. Vérifiez votre réseau et réessayez.');
  const result = await response.json().catch(() => null) as (T & { error?: string }) | null;
  if (!response.ok || !result) throw new Error(result?.error ?? 'Service momentanément indisponible. Réessayez.');
  return result;
}

export async function uploadToTarget(bucket: string, target: UploadTarget, file: Blob, contentType: string): Promise<void> {
  const { error } = await supabasePublic.storage.from(bucket)
    .uploadToSignedUrl(target.path, target.uploadToken, file, { contentType });
  if (error) throw new Error('L\'envoi du fichier a échoué. Vérifiez votre réseau et réessayez.');
}
