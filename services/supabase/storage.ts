import { supabase } from './client';

const BUCKET = 'product-images';

// Photos produit : même règle que l'appli (buyer_app/lib/utils/product_thumbnail.dart,
// envoi à 1600 px dans product_form_screen.dart) et le script de rattrapage
// (scripts/backfill-product-thumbs.mjs) ; URL de la miniature lue par les pages
// boutique : renderer/lib/product-thumb.ts. À changer ensemble.
const MAX_SIDE      = 1600;
const QUALITY       = 0.82;
const THUMB_WIDTH   = 640;
const THUMB_QUALITY = 0.75;

/** `<établissement>/<horodatage>.jpg` → `<établissement>/<horodatage>_thumb.jpg` */
export function productThumbPath(path: string): string {
  return path.replace(/\.(jpe?g|png|webp)$/i, '_thumb.jpg');
}

/**
 * Image redessinée à [maxWidth] × [maxHeight] au plus (jamais agrandie), orientation
 * EXIF appliquée. JPEG sur fond blanc, ou PNG si [png] (transparence gardée).
 * null : navigateur incapable de la lire (HEIC sous Chrome…) — l'appelant garde le fichier.
 */
async function redraw(
  file: Blob,
  maxWidth: number,
  maxHeight: number,
  quality: number,
  png: boolean,
): Promise<Blob | null> {
  if (typeof document === 'undefined' || typeof createImageBitmap === 'undefined') return null;
  try {
    const bitmap = await createImageBitmap(file, { imageOrientation: 'from-image' });
    const scale  = Math.min(1, maxWidth / bitmap.width, maxHeight / bitmap.height);
    const canvas = document.createElement('canvas');
    canvas.width  = Math.max(1, Math.round(bitmap.width * scale));
    canvas.height = Math.max(1, Math.round(bitmap.height * scale));
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;
    if (!png) {
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
    }
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    bitmap.close();
    return await new Promise<Blob | null>((resolve) =>
      canvas.toBlob(resolve, png ? 'image/png' : 'image/jpeg', quality));
  } catch {
    return null;
  }
}

/**
 * Upload une image produit dans Supabase Storage.
 * Retourne l'URL publique de l'image.
 *
 * Redimensionnée à 1600 px (une photo de téléphone brute pèse plusieurs Mo, téléchargés
 * par chaque client de la boutique), avec une miniature de 640 px pour les listes de
 * l'appli. Si le navigateur ne sait pas lire l'image, elle part telle quelle.
 */
export async function uploadProductImage(
  businessId: string,
  file: File
): Promise<string> {
  const png     = file.type === 'image/png';
  const resized = await redraw(file, MAX_SIDE, MAX_SIDE, QUALITY, png);
  const ext     = resized ? (png ? 'png' : 'jpg') : (file.name.split('.').pop() ?? 'jpg');
  const path    = `${businessId}/${Date.now()}.${ext}`;

  const { error } = await supabase.storage
    .from(BUCKET)
    .upload(path, resized ?? file, { upsert: true, contentType: resized ? resized.type : file.type || undefined });

  if (error) throw new Error(error.message);

  // Miniature : un plus, son échec ne bloque jamais l'enregistrement du produit (les
  // listes chargent alors la photo entière ; le script de rattrapage la crée)
  const thumbPath = productThumbPath(path);
  if (thumbPath !== path) {
    const thumb = await redraw(resized ?? file, THUMB_WIDTH, Number.MAX_SAFE_INTEGER, THUMB_QUALITY, false);
    if (thumb) {
      const { error: thumbError } = await supabase.storage
        .from(BUCKET)
        .upload(thumbPath, thumb, { upsert: true, contentType: 'image/jpeg' });
      if (thumbError) console.warn('Miniature produit non envoyée :', thumbError.message);
    }
  }

  const { data } = supabase.storage.from(BUCKET).getPublicUrl(path);
  return data.publicUrl;
}

/**
 * Upload une image pour le menu du jour.
 */
export async function uploadMenuImage(businessId: string, file: File): Promise<string> {
  // Même redimensionnement que les photos produit (pas de miniature : hors appli)
  const png     = file.type === 'image/png';
  const resized = await redraw(file, MAX_SIDE, MAX_SIDE, QUALITY, png);
  const ext     = resized ? (png ? 'png' : 'jpg') : (file.name.split('.').pop() ?? 'jpg');
  const path    = `${businessId}/menu/${Date.now()}.${ext}`;

  const { error } = await supabase.storage
    .from(BUCKET)
    .upload(path, resized ?? file, { upsert: true, contentType: resized ? resized.type : file.type || undefined });

  if (error) throw new Error(error.message);

  const { data } = supabase.storage.from(BUCKET).getPublicUrl(path);
  return data.publicUrl;
}

/**
 * Supprime une image produit à partir de son URL publique.
 */
export async function deleteProductImage(publicUrl: string): Promise<void> {
  // Extraire le path depuis l'URL publique
  const marker = `/storage/v1/object/public/${BUCKET}/`;
  const idx = publicUrl.indexOf(marker);
  if (idx === -1) return;
  const path = publicUrl.slice(idx + marker.length);

  const thumbPath = productThumbPath(path);
  await supabase.storage.from(BUCKET).remove(thumbPath === path ? [path] : [path, thumbPath]);
}
