/**
 * Miniature d'une photo produit : même règle que l'app (buyer_app/lib/utils/
 * product_thumbnail.dart), l'envoi web (productThumbPath dans services/supabase/
 * storage.ts) et le script de rattrapage (scripts/backfill-product-thumbs.mjs).
 * À changer ensemble.
 *
 * `<établissement>/<horodatage>.<ext>` → `<établissement>/<horodatage>_thumb.jpg`,
 * même bucket public product-images, 640 px de large au plus : quelques dizaines de
 * Ko au lieu de la photo entière (jusqu'à plusieurs Mo pour une photo envoyée avant
 * la compression) — c'est le forfait mobile du client.
 */
const BUCKET_MARKER = '/storage/v1/object/public/product-images/';
const IMAGE_EXT = /\.(jpe?g|png|webp)$/i;

/**
 * URL de la miniature d'une photo du bucket product-images ; null pour une autre
 * image (lien externe, autre bucket) ou une URL qui est déjà une miniature.
 */
export function productThumbUrl(url: string | null | undefined): string | null {
  if (!url || !url.includes(BUCKET_MARKER)) return null;
  const query = url.indexOf('?');
  const path = query < 0 ? url : url.slice(0, query);
  if (path.endsWith('_thumb.jpg') || !IMAGE_EXT.test(path)) return null;
  return path.replace(IMAGE_EXT, '_thumb.jpg');
}
