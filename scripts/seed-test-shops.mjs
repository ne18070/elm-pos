#!/usr/bin/env node
/**
 * Crée des boutiques et des prestataires de TEST (logos, photos produits,
 * catégories, prestations) pour l'app ELM Boutique et le dashboard.
 *
 * Tout appartient à UN compte propriétaire de test (SEED_EMAIL ci-dessous) :
 * c'est ce compte qui sert à tout retrouver et à tout supprimer (--clean).
 * Il peut aussi se connecter à l'espace partenaire de l'app et au dashboard
 * (le mot de passe est affiché à la fin).
 *
 * Usage (depuis la racine du repo) :
 *   node scripts/seed-test-shops.mjs --confirm             crée les données
 *   node scripts/seed-test-shops.mjs --confirm --reset     supprime puis recrée
 *   node scripts/seed-test-shops.mjs --confirm --clean     supprime tout (compte compris)
 *   Options : --unlisted  (hors annuaire de l'app)  --no-photos  (images générées localement)
 *
 * Lit NEXT_PUBLIC_SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY dans renderer/.env.local
 * (ou dans l'environnement). Mot de passe imposé : SEED_PASSWORD=...
 *
 * Images : logos par DiceBear (initiales, PNG), photos par loremflickr (mot-clé
 * du produit) puis picsum (photo libre sans rapport) si loremflickr ne répond pas.
 * Sans réseau vers ces services, une image dégradée est générée localement : le
 * script ne dépend d'aucun service externe pour réussir.
 */

import { readFileSync, existsSync } from 'node:fs';
import { deflateSync } from 'node:zlib';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { createClient } from '@supabase/supabase-js';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SEED_EMAIL = 'seed-test-shops@elm-test.invalid';
const SEED_NAME = 'Compte test (boutiques fictives)';
const ORG_NAME = 'ELM — données de test';

const args = new Set(process.argv.slice(2));
const CONFIRM = args.has('--confirm');
const CLEAN = args.has('--clean');
const RESET = args.has('--reset');
const LISTED = !args.has('--unlisted');
const PHOTOS = !args.has('--no-photos');

// ─── Données fictives ────────────────────────────────────────────────────────
// kind: 'boutique' (produits) | 'service' (prestations) | 'mixte' (les deux)
// photo: mot-clé anglais loremflickr pour l'image du produit
const SHOPS = [
  {
    name: 'Teranga Mode', kind: 'boutique', color: 'c2410c', address: 'Sacré-Cœur 3, Dakar',
    description: 'Prêt-à-porter homme et femme, wax et créations locales.',
    categories: {
      'Femme': [
        ['Robe wax évasée', 18000, 'dress'], ['Ensemble boubou brodé', 35000, 'fashion'],
        ['Jupe crayon wax', 12000, 'skirt'], ['Foulard en soie', 6500, 'scarf'],
      ],
      'Homme': [
        ['Chemise lin manches courtes', 14000, 'shirt'], ['Grand boubou bazin', 45000, 'tailor'],
        ['Pantalon chino', 15000, 'trousers'],
      ],
      'Accessoires': [
        ['Sac cabas en cuir', 22000, 'handbag'], ['Sandales cuir artisanales', 11000, 'sandals'],
        ['Bracelet perles', 3500, 'bracelet'],
      ],
    },
  },
  {
    name: 'Épicerie Baobab', kind: 'boutique', color: '15803d', address: 'Médina, rue 11, Dakar',
    description: 'Produits du terroir, céréales locales et épicerie fine.',
    categories: {
      'Épicerie': [
        ['Riz parfumé 5 kg', 6500, 'rice'], ['Huile d\'arachide 1 L', 1800, 'oil'],
        ['Thiakry sachet 500 g', 1200, 'cereal'], ['Café Touba 250 g', 1500, 'coffee'],
      ],
      'Boissons': [
        ['Jus de bissap 1 L', 1000, 'juice'], ['Jus de bouye 1 L', 1200, 'smoothie'],
        ['Eau minérale pack 6', 2400, 'water'],
      ],
      'Fruits & légumes': [
        ['Mangues (le kg)', 1500, 'mango'], ['Tomates (le kg)', 800, 'tomato'],
        ['Oignons (le kg)', 600, 'onion'],
      ],
    },
  },
  {
    name: 'Kër Tech', kind: 'boutique', color: '1d4ed8', address: 'Plateau, avenue Pompidou, Dakar',
    description: 'Téléphones, accessoires et petite électronique.',
    categories: {
      'Téléphones': [
        ['Smartphone 128 Go', 115000, 'smartphone'], ['Téléphone basique double SIM', 12000, 'phone'],
      ],
      'Accessoires': [
        ['Écouteurs sans fil', 15000, 'earbuds'], ['Chargeur rapide 25 W', 6000, 'charger'],
        ['Coque silicone', 2500, 'phonecase'], ['Batterie externe 20 000 mAh', 14000, 'powerbank'],
      ],
      'Maison': [
        ['Enceinte Bluetooth', 18000, 'speaker'], ['Ventilateur rechargeable', 22000, 'fan'],
      ],
    },
  },
  {
    name: 'Pâtisserie Ndiaye & Fils', kind: 'boutique', color: 'be185d', address: 'Liberté 6, Dakar',
    description: 'Gâteaux sur commande, viennoiseries et pain frais.',
    categories: {
      'Gâteaux': [
        ['Gâteau d\'anniversaire 8 parts', 15000, 'cake'], ['Fraisier', 12000, 'strawberry'],
        ['Tarte au citron', 8000, 'tart'],
      ],
      'Viennoiseries': [
        ['Croissant', 400, 'croissant'], ['Pain au chocolat', 450, 'pastry'],
        ['Baguette tradition', 250, 'bread'],
      ],
    },
  },
  {
    name: 'Garage Auto Sahel', kind: 'service', color: '334155', address: 'Zone industrielle, Hann, Dakar',
    description: 'Entretien et réparation toutes marques. Diagnostic gratuit.',
    services: {
      'Entretien': [
        ['Vidange + filtre à huile', 25000, 60], ['Révision complète', 60000, 180],
        ['Changement plaquettes de frein', 30000, 90],
      ],
      'Lavage': [
        ['Lavage extérieur', 3000, 30], ['Lavage complet intérieur/extérieur', 7000, 60],
      ],
      'Mécanique': [
        ['Diagnostic électronique', 10000, 45], ['Remplacement batterie', 5000, 30],
        ['Climatisation : recharge', 20000, 60],
      ],
    },
  },
  {
    name: 'Salon Beauté Awa', kind: 'mixte', color: '7c3aed', address: 'Ouakam, cité Avion, Dakar',
    description: 'Coiffure, tresses, onglerie et soins. Sur rendez-vous.',
    services: {
      'Coiffure': [
        ['Tresses africaines', 15000, 240], ['Pose de perruque', 10000, 90],
        ['Brushing', 5000, 45],
      ],
      'Ongles': [
        ['Pose vernis semi-permanent', 6000, 60], ['Manucure complète', 8000, 75],
      ],
      'Soins': [
        ['Soin du visage', 12000, 60], ['Épilation sourcils', 2000, 15],
      ],
    },
    categories: {
      'Produits capillaires': [
        ['Huile de karité 250 ml', 3500, 'shea'], ['Shampoing doux', 4500, 'shampoo'],
        ['Mèches synthétiques', 6000, 'hair'],
      ],
    },
  },
  {
    name: 'Atelier Couture Diarra', kind: 'service', color: 'a16207', address: 'Grand Yoff, Dakar',
    description: 'Couture sur mesure, retouches et broderie.',
    services: {
      'Sur mesure': [
        ['Boubou homme sur mesure', 25000, 2880], ['Robe de soirée sur mesure', 40000, 4320],
      ],
      'Retouches': [
        ['Ourlet pantalon', 1500, 30], ['Ajustement taille', 3000, 60], ['Changement fermeture', 2000, 30],
      ],
      'Broderie': [['Broderie col et manches', 10000, 1440]],
    },
  },
  {
    name: 'Clean Express Pressing', kind: 'service', color: '0e7490', address: 'Mermoz, Dakar',
    description: 'Pressing, blanchisserie et repassage. Livraison à domicile.',
    services: {
      'Pressing': [
        ['Costume 2 pièces', 4000, 2880], ['Chemise', 800, 1440], ['Robe', 2500, 2880],
      ],
      'Blanchisserie': [['Linge au kilo', 1500, 1440], ['Couette', 6000, 4320]],
      'Repassage': [['Repassage (la pièce)', 300, 1440]],
    },
  },
];

// ─── Environnement ───────────────────────────────────────────────────────────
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

// ─── PNG local (repli sans réseau) ───────────────────────────────────────────
const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
function crc32(buf) {
  let c = 0xffffffff;
  for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
const hexRgb = (hex) => [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16));

/** Dégradé diagonal de la couleur de la boutique + motif de cercles (sans texte). */
function localPng(w, h, hex, seed) {
  const [r, g, b] = hexRgb(hex);
  const raw = Buffer.alloc((w * 3 + 1) * h);
  const cx = w * (0.3 + (seed % 5) * 0.1), cy = h * (0.35 + (seed % 3) * 0.1), rad = Math.min(w, h) * 0.28;
  for (let y = 0; y < h; y++) {
    raw[y * (w * 3 + 1)] = 0;
    for (let x = 0; x < w; x++) {
      const t = (x / w + y / h) / 2;
      let k = 1.15 - t * 0.55;
      const d = Math.hypot(x - cx, y - cy);
      if (d < rad) k += 0.35;
      else if (d < rad * 1.6) k += 0.12;
      const o = y * (w * 3 + 1) + 1 + x * 3;
      raw[o] = Math.min(255, r * k); raw[o + 1] = Math.min(255, g * k); raw[o + 2] = Math.min(255, b * k);
    }
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8; ihdr[9] = 2; // 8 bits, RGB
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0)),
  ]);
}

async function download(url, minBytes = 2000) {
  try {
    const res = await fetch(url, { redirect: 'follow', signal: AbortSignal.timeout(20000) });
    const type = res.headers.get('content-type') ?? '';
    if (!res.ok || !type.startsWith('image/')) return null;
    const buf = Buffer.from(await res.arrayBuffer());
    if (buf.length < minBytes) return null;
    return { buf, type: type.split(';')[0], ext: type.includes('png') ? 'png' : 'jpg' };
  } catch {
    return null;
  }
}

async function logoImage(shop, i) {
  if (PHOTOS) {
    const url = `https://api.dicebear.com/9.x/initials/png?seed=${encodeURIComponent(shop.name)}`
      + `&backgroundColor=${shop.color}&size=256&fontWeight=700&chars=2`;
    const img = await download(url, 500);
    if (img) return img;
  }
  return { buf: localPng(256, 256, shop.color, i), type: 'image/png', ext: 'png' };
}

async function productImage(shop, keyword, lock) {
  if (PHOTOS) {
    // Photo du sujet si loremflickr répond, sinon photo libre aléatoire (picsum)
    const img = await download(`https://loremflickr.com/800/600/${encodeURIComponent(keyword)}?lock=${lock}`)
      ?? await download(`https://picsum.photos/seed/elm-${keyword}-${lock}/800/600`);
    if (img) return img;
  }
  return { buf: localPng(800, 600, shop.color, lock), type: 'image/png', ext: 'png' };
}

// ─── Supabase ────────────────────────────────────────────────────────────────
function must(result, what) {
  if (result.error) throw new Error(`${what} : ${result.error.message}`);
  return result.data;
}

async function findSeedUser(admin) {
  for (let page = 1; page < 50; page++) {
    const data = must(await admin.auth.admin.listUsers({ page, perPage: 200 }), 'liste des comptes');
    const user = data.users.find((u) => u.email === SEED_EMAIL);
    if (user) return user;
    if (data.users.length < 200) return null;
  }
  return null;
}

async function removeFolder(admin, bucket, prefix) {
  const { data } = await admin.storage.from(bucket).list(prefix, { limit: 1000 });
  const files = (data ?? []).filter((f) => f.id).map((f) => `${prefix}/${f.name}`);
  if (files.length) await admin.storage.from(bucket).remove(files);
}

async function clean(admin, { keepUser = false } = {}) {
  const user = await findSeedUser(admin);
  if (!user) { console.log('Aucune donnée de test à supprimer.'); return; }
  const businesses = must(await admin.from('businesses').select('id, name').eq('owner_id', user.id), 'boutiques de test');
  for (const b of businesses) {
    await removeFolder(admin, 'business-logos', b.id);
    await removeFolder(admin, 'product-images', b.id);
  }
  // Le compte d'abord détaché de ses boutiques, puis suppression (cascade sur le contenu)
  must(await admin.from('users').update({ business_id: null }).eq('id', user.id), 'détachement du compte');
  must(await admin.from('subscriptions').delete().eq('owner_id', user.id), 'abonnement de test');
  if (businesses.length) {
    must(await admin.from('businesses').delete().in('id', businesses.map((b) => b.id)), 'suppression des boutiques');
  }
  must(await admin.from('organizations').delete().eq('owner_id', user.id), 'organisation de test');
  console.log(`🧹 ${businesses.length} établissement(s) de test supprimé(s).`);
  if (!keepUser) {
    must(await admin.auth.admin.deleteUser(user.id), 'suppression du compte');
    console.log(`🧹 Compte ${SEED_EMAIL} supprimé.`);
  }
}

async function ensureUser(admin, password) {
  let user = await findSeedUser(admin);
  if (user) {
    must(await admin.auth.admin.updateUserById(user.id, { password }), 'mot de passe du compte');
  } else {
    user = must(await admin.auth.admin.createUser({
      email: SEED_EMAIL, password, email_confirm: true,
      user_metadata: { full_name: SEED_NAME, role: 'owner' },
    }), 'création du compte').user;
  }
  // La ligne public.users est créée par le trigger handle_new_user
  must(await admin.from('users').upsert(
    { id: user.id, email: SEED_EMAIL, full_name: SEED_NAME, role: 'owner' },
    { onConflict: 'id' },
  ), 'profil du compte');
  return user;
}

async function createShop(admin, shop, i, ownerId, orgId) {
  const sellsProducts = !!shop.categories;
  const hasServices = !!shop.services;
  const phone = `+221 70 000 00 ${String(10 + i).padStart(2, '0')}`; // numéros fictifs
  const row = {
    name: shop.name,
    denomination: shop.name,
    type: hasServices && !sellsProducts ? 'service' : 'retail',
    types: [hasServices && !sellsProducts ? 'service' : 'retail'],
    features: [...(sellsProducts ? ['retail', 'stock'] : []), ...(hasServices ? ['service'] : [])],
    currency: 'XOF',
    tax_rate: 0,
    owner_id: ownerId,
    organization_id: orgId,
    phone,
    address: shop.address,
    directory_listed: LISTED,
    onboarding_done: true,
  };
  let res = await admin.from('businesses').insert({ ...row, description: shop.description }).select('id, public_slug').single();
  if (res.error && /description/.test(res.error.message)) {
    res = await admin.from('businesses').insert(row).select('id, public_slug').single();
  }
  const biz = must(res, `boutique « ${shop.name} »`);
  must(await admin.from('business_members').insert({ business_id: biz.id, user_id: ownerId, role: 'owner' }), 'membre owner');

  // Logo
  const logo = await logoImage(shop, i);
  const logoPath = `${biz.id}/logo.${logo.ext}`;
  must(await admin.storage.from('business-logos').upload(logoPath, logo.buf, { contentType: logo.type, upsert: true }), 'logo');
  const logoUrl = admin.storage.from('business-logos').getPublicUrl(logoPath).data.publicUrl;
  must(await admin.from('businesses').update({ logo_url: logoUrl }).eq('id', biz.id), 'logo_url');

  // Produits (photos)
  let products = 0;
  let sort = 0;
  for (const [catName, items] of Object.entries(shop.categories ?? {})) {
    const cat = must(await admin.from('categories')
      .insert({ business_id: biz.id, name: catName, color: `#${shop.color}`, sort_order: sort++ })
      .select('id').single(), `catégorie ${catName}`);
    for (const [name, price, keyword] of items) {
      const lock = i * 100 + products;
      const img = await productImage(shop, keyword, lock);
      const imgPath = `${biz.id}/seed-${lock}.${img.ext}`;
      must(await admin.storage.from('product-images').upload(imgPath, img.buf, { contentType: img.type, upsert: true }), 'photo produit');
      const imageUrl = admin.storage.from('product-images').getPublicUrl(imgPath).data.publicUrl;
      must(await admin.from('products').insert({
        business_id: biz.id, category_id: cat.id, name, price,
        image_url: imageUrl, is_active: true, track_stock: true, stock: 5 + ((lock * 7) % 40),
        description: `${name} — article de démonstration.`,
      }), `produit ${name}`);
      products++;
      process.stdout.write('.');
    }
  }

  // Prestations
  let services = 0;
  sort = 0;
  for (const [catName, items] of Object.entries(shop.services ?? {})) {
    const cat = must(await admin.from('service_categories')
      .insert({ business_id: biz.id, name: catName, color: `#${shop.color}`, sort_order: sort++ })
      .select('id').single(), `catégorie de prestations ${catName}`);
    let order = 0;
    for (const [name, price, duration] of items) {
      must(await admin.from('service_catalog').insert({
        business_id: biz.id, category_id: cat.id, name, price, duration_min: duration,
        is_active: true, sort_order: order++,
      }), `prestation ${name}`);
      services++;
    }
  }
  console.log(`\n✅ ${shop.name} — ${products} produit(s), ${services} prestation(s) — /boutique/${biz.public_slug ?? biz.id}`);
  return biz;
}

async function main() {
  const env = loadEnv();
  const url = env.NEXT_PUBLIC_SUPABASE_URL || env.SUPABASE_URL;
  const key = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) {
    console.error('NEXT_PUBLIC_SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont requis (renderer/.env.local).');
    process.exit(1);
  }
  console.log(`Projet Supabase : ${url}`);
  if (!CONFIRM) {
    console.log('\nAperçu : ' + SHOPS.length + ' établissements fictifs ('
      + SHOPS.map((s) => s.name).join(', ') + ').');
    console.log(`Ils seront ${LISTED ? 'VISIBLES dans l\'annuaire de l\'app' : 'hors annuaire (--unlisted)'}.`);
    console.log('Relancez avec --confirm pour écrire dans ce projet.');
    return;
  }

  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

  if (CLEAN) { await clean(admin); return; }

  const existing = await findSeedUser(admin);
  if (existing) {
    const { count } = await admin.from('businesses').select('id', { count: 'exact', head: true }).eq('owner_id', existing.id);
    if (count && !RESET) {
      console.log(`${count} établissement(s) de test existent déjà. --reset pour les recréer, --clean pour les supprimer.`);
      return;
    }
    if (count) await clean(admin, { keepUser: true });
  }

  const password = env.SEED_PASSWORD || `Test-${randomBytes(6).toString('base64url')}`;
  const user = await ensureUser(admin, password);

  const org = must(await admin.from('organizations')
    .insert({ legal_name: ORG_NAME, denomination: ORG_NAME, owner_id: user.id, country: 'SN', currency: 'XOF' })
    .select('id').single(), 'organisation');

  const created = [];
  for (const [i, shop] of SHOPS.entries()) created.push(await createShop(admin, shop, i, user.id, org.id));

  // Établissement actif du compte + abonnement actif 1 an (espace partenaire, dashboard)
  must(await admin.from('users').update({ business_id: created[0].id, role: 'owner' }).eq('id', user.id), 'établissement actif');
  const sub = {
    business_id: created[0].id, owner_id: user.id, status: 'active',
    activated_at: new Date().toISOString(),
    expires_at: new Date(Date.now() + 365 * 86400_000).toISOString(),
    payment_note: 'Données de test (seed-test-shops)',
  };
  const { data: current } = await admin.from('subscriptions').select('id').eq('owner_id', user.id).maybeSingle();
  if (current) must(await admin.from('subscriptions').update(sub).eq('id', current.id), 'abonnement');
  else {
    // Le trigger d'essai a pu créer une ligne par établissement : on la reprend
    const { data: byBiz } = await admin.from('subscriptions').select('id').eq('business_id', created[0].id).maybeSingle();
    if (byBiz) must(await admin.from('subscriptions').update(sub).eq('id', byBiz.id), 'abonnement');
    else must(await admin.from('subscriptions').insert(sub), 'abonnement');
  }

  console.log('\n──────────────────────────────────────────────');
  console.log(`${created.length} établissements créés.`);
  console.log(`Compte propriétaire : ${SEED_EMAIL}`);
  console.log(`Mot de passe        : ${password}`);
  console.log('Suppression         : node scripts/seed-test-shops.mjs --confirm --clean');
}

main().catch((err) => {
  console.error('\n❌', err.message);
  process.exit(1);
});
