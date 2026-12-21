import { cache } from 'react';
import { supabasePublic as db } from '@services/supabase/public-client';
import { findPublicBusinessWithOptional } from '@services/supabase/public-business-ref';
import { formatCurrency } from '@/lib/utils';

/**
 * Ce que montrent les aperçus des liens partagés (WhatsApp, Facebook, Google) :
 * boutique, produit ou prestation. Lu côté serveur avec la clé publique — jamais plus
 * que ce que la page publique affiche déjà. Introuvable ou réseau en échec : null,
 * l'appelant montre l'aperçu général.
 */
export type ShopKind = 'boutique' | 'services';

export interface ShareShop {
  id: string;
  /** Adresse stable : public_slug, sinon l'id */
  ref: string;
  name: string;
  currency: string;
  logo: string | null;
  phone: string | null;
  address: string | null;
  description: string | null;
  /** Dernière photo de produit, pour la vignette d'une boutique */
  cover: string | null;
  /** Dans l'annuaire : indexable par Google */
  listed: boolean;
}

export interface ShareItem {
  id: string;
  name: string;
  /** « 1 500 FCFA », « À partir de 1 500 FCFA », « Prix sur devis » */
  price: string;
  description: string | null;
  photo: string | null;
}

/** Export statique (app de bureau) : aucune lecture au build, les pages n'ont pas d'aperçu */
export const isStaticExport = process.env.ELECTRON_BUILD === '1';

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

interface Row {
  id: string; name: string; currency: string | null; logo_url: string | null; phone: string | null;
  address: string | null; public_slug: string | null; description?: string | null;
}

export const loadShop = cache(async (ref: string): Promise<ShareShop | null> => {
  if (isStaticExport) return null;
  try {
    const b = await findPublicBusinessWithOptional<Row>(
      ref, 'id, name, currency, logo_url, phone, address, public_slug', ['description']);
    if (!b) return null;
    const [visibility, cover] = await Promise.all([
      db.rpc('directory_visibility', { p_ids: [b.id] }),
      db.from('products').select('image_url').eq('business_id', b.id).eq('is_active', true)
        .not('image_url', 'is', null).order('created_at', { ascending: false }).limit(1).maybeSingle(),
    ]);
    return {
      id: b.id,
      ref: b.public_slug || b.id,
      name: b.name.trim(),
      currency: b.currency ?? 'XOF',
      logo: b.logo_url || null,
      phone: b.phone || null,
      address: b.address?.trim() || null,
      description: b.description?.trim() || null,
      cover: cover.data?.image_url || null,
      listed: visibility.data?.[0]?.listed === true,
    };
  } catch (e) {
    console.error('[share] boutique', e instanceof Error ? e.message : e);
    return null;
  }
});

/** Même règle que l'appli (BoutiqueProduct.fromPrice) : l'option la moins chère, « À partir de » si elles diffèrent */
function productPrice(price: number, variants: { price_modifier?: number }[] | null, currency: string): string {
  const prices = variants?.length ? variants.map((v) => price + Number(v.price_modifier ?? 0)) : [price];
  const min = Math.min(...prices);
  return `${prices.some((p) => p !== min) ? 'À partir de ' : ''}${formatCurrency(min, currency)}`;
}

interface ItemRow {
  id: string; name: string; description: string | null; price: number | null;
  image_url?: string | null; variants?: { price_modifier?: number }[] | null;
}

/** Produit ou prestation EN LIGNE de cette boutique ; null sinon (masqué, supprimé, autre boutique) */
export const loadItem = cache(async (kind: ShopKind, shop: ShareShop, id: string): Promise<ShareItem | null> => {
  if (isStaticExport || !UUID.test(id)) return null;
  try {
    const { data, error } = kind === 'boutique'
      ? await db.from('products').select('id, name, description, price, image_url, variants')
        .eq('id', id).eq('business_id', shop.id).eq('is_active', true).maybeSingle()
      : await db.from('service_catalog').select('id, name, description, price')
        .eq('id', id).eq('business_id', shop.id).eq('is_active', true).maybeSingle();
    if (error) throw new Error(error.message);
    if (!data) return null;
    const row = data as unknown as ItemRow;
    const price = Number(row.price ?? 0);
    return {
      id: row.id,
      name: row.name.trim(),
      price: kind === 'boutique' ? productPrice(price, row.variants ?? null, shop.currency)
        : price > 0 ? formatCurrency(price, shop.currency) : 'Prix sur devis',
      description: row.description?.trim() || null,
      photo: row.image_url || null,
    };
  } catch (e) {
    console.error('[share] article', e instanceof Error ? e.message : e);
    return null;
  }
});
