#!/usr/bin/env node
/**
 * Crée la miniature (640 px, JPEG) des photos produit envoyées avant les miniatures.
 *
 * L'appli et le dashboard envoient maintenant `<établissement>/<horodatage>.<ext>` ET
 * `<établissement>/<horodatage>_thumb.jpg` (bucket public product-images) ; les listes de
 * l'appli chargent la miniature et reviennent à la photo entière si elle manque. Ce
 * script crée les miniatures manquantes des photos plus anciennes. Il n'écrit QUE des
 * fichiers `_thumb.jpg` absents : aucune photo existante n'est modifiée ni supprimée.
 *
 * Même règle que buyer_app/lib/utils/product_thumbnail.dart et
 * services/supabase/storage.ts (productThumbPath) et renderer/lib/product-thumb.ts :
 * à changer ensemble.
 *
 * Usage (depuis la racine du repo) :
 *   node scripts/backfill-product-thumbs.mjs             liste ce qui manque (rien n'est écrit)
 *   node scripts/backfill-product-thumbs.mjs --confirm   crée les miniatures manquantes
 *
 * Lit NEXT_PUBLIC_SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY dans renderer/.env.local
 * (ou dans l'environnement). Rejouable : une miniature existante est ignorée.
 * sharp vient de Next.js (dépendance indirecte, déjà installée avec le renderer).
 */

import { readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { createClient } from '@supabase/supabase-js';
import sharp from 'sharp';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BUCKET = 'product-images';
const THUMB_WIDTH = 640;
const THUMB_QUALITY = 75;
const IMAGE = /\.(jpe?g|png|webp)$/i;
const CONFIRM = process.argv.includes('--confirm');

function loadEnv() {
  const file = path.join(ROOT, 'renderer', '.env.local');
  const env = {};
  if (existsSync(file)) {
    for (const line of readFileSync(file, 'utf8').split(/\r?\n/)) {
      const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);
      if (m) env[m[1]] = m[2].replace(/^["']|["']$/g, '');
    }
  }
  return { ...env, ...process.env };
}

const thumbPathOf = (p) => p.replace(IMAGE, '_thumb.jpg');

/** Tous les éléments d'un dossier du bucket (pages de 1000) */
async function listAll(storage, prefix) {
  const items = [];
  for (let offset = 0; ; offset += 1000) {
    const { data, error } = await storage.list(prefix, { limit: 1000, offset, sortBy: { column: 'name', order: 'asc' } });
    if (error) throw new Error(`Lecture de « ${prefix || '/'} » impossible : ${error.message}`);
    items.push(...data);
    if (data.length < 1000) return items;
  }
}

async function main() {
  const env = loadEnv();
  const url = env.NEXT_PUBLIC_SUPABASE_URL;
  const key = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) {
    console.error('NEXT_PUBLIC_SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont requis (renderer/.env.local).');
    process.exit(1);
  }
  const storage = createClient(url, key, { auth: { persistSession: false } }).storage.from(BUCKET);

  // Premier niveau : un dossier par établissement (les fichiers ont un id null)
  const folders = (await listAll(storage, '')).filter((item) => item.id === null).map((item) => item.name);
  let missing = 0;
  let created = 0;
  let failed = 0;

  for (const folder of folders) {
    // Photos du dossier lui-même seulement : les sous-dossiers (menu/) sont hors appli
    const files = (await listAll(storage, folder)).filter((item) => item.id !== null).map((item) => item.name);
    const names = new Set(files);
    for (const name of files) {
      if (!IMAGE.test(name) || name.endsWith('_thumb.jpg')) continue;
      const thumbName = thumbPathOf(name);
      if (names.has(thumbName)) continue;
      missing += 1;
      const source = `${folder}/${name}`;
      if (!CONFIRM) {
        console.log(`manque : ${source}`);
        continue;
      }
      try {
        const { data, error } = await storage.download(source);
        if (error) throw new Error(error.message);
        const thumb = await sharp(Buffer.from(await data.arrayBuffer()))
          .rotate() // orientation EXIF
          .resize({ width: THUMB_WIDTH, withoutEnlargement: true })
          .flatten({ background: '#ffffff' }) // transparence d'un PNG
          .jpeg({ quality: THUMB_QUALITY })
          .toBuffer();
        const { error: upError } = await storage.upload(`${folder}/${thumbName}`, thumb, {
          contentType: 'image/jpeg',
          upsert: false,
        });
        if (upError) throw new Error(upError.message);
        created += 1;
        console.log(`créée : ${folder}/${thumbName} (${Math.round(thumb.length / 1024)} Ko)`);
      } catch (error) {
        failed += 1;
        console.warn(`échec : ${source} — ${error.message}`);
      }
    }
  }

  console.log(
    CONFIRM
      ? `\n${created} miniature(s) créée(s), ${failed} échec(s), sur ${missing} manquante(s).`
      : `\n${missing} miniature(s) manquante(s). Relancer avec --confirm pour les créer.`,
  );
  if (failed > 0) process.exitCode = 1;
}

main().catch((error) => {
  console.error(error.message ?? error);
  process.exit(1);
});
