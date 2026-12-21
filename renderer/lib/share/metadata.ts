import type { Metadata } from 'next';
import { APP_STORE_ID } from '@/lib/mobile-app';
import { loadItem, loadShop, type ShareItem, type ShareShop, type ShopKind } from './data';

/** À augmenter quand le dessin des vignettes change : nouvelle adresse, donc relue par WhatsApp et Facebook */
export const DESIGN = 1;

export const ELM_CARD = `/apercu/elm/site/${DESIGN}.jpg`;
export const APP_CARD = `/apercu/app/telecharger/${DESIGN}.jpg`;

/** Titre, texte et image d'un lien partagé. Next ne complète pas openGraph / twitter
 *  d'une page avec ceux du parent : tout est donné ensemble, sinon l'image disparaît. */
export function shareMetadata({ title, description, path, image, alt, siteName = 'ELM' }: {
  title: string; description: string; path: string; image: string; alt: string; siteName?: string;
}): Pick<Metadata, 'openGraph' | 'twitter'> {
  const images = [{ url: image, width: 1200, height: 630, alt, type: 'image/jpeg' }];
  return {
    openGraph: { type: 'website', locale: 'fr_SN', siteName, title, description, url: path, images },
    twitter: { card: 'summary_large_image', title, description, images },
  };
}

/** Pages de l'acheteur sans boutique précise (app, mes boutiques, confirmation) */
export const appShare = (path: string) => shareMetadata({
  title: 'ELM Boutique — commandez depuis votre téléphone',
  description: 'Trouvez les boutiques et services près de chez vous, commandez et suivez vos achats dans l’app. Gratuit, sur Android et iPhone.',
  path, image: APP_CARD, alt: 'Application ELM Boutique', siteName: 'ELM Boutique',
});

function clip(text: string, max: number): string {
  const t = text.replace(/\s+/g, ' ').trim();
  return t.length <= max ? t : `${t.slice(0, max - 1).replace(/\s+\S*$/, '')}…`;
}

/** Change dès qu'une donnée montrée sur la vignette change (prix, photo…) : jamais d'ancien prix gardé en cache */
function version(...parts: (string | null)[]): string {
  const text = [DESIGN, ...parts].join('|');
  let h = 5381;
  for (let i = 0; i < text.length; i++) h = ((h * 33) ^ text.charCodeAt(i)) >>> 0;
  return h.toString(36);
}

const shopPath = (kind: ShopKind, shop: ShareShop) => `/${kind}/${encodeURIComponent(shop.ref)}`;

const smartBanner: Metadata = APP_STORE_ID ? { itunes: { appId: APP_STORE_ID } } : {};

/** Aperçu d'une boutique (ou de ses services), et de l'article d'un lien direct */
export async function shopMetadata(kind: ShopKind, ref: string, itemId?: string): Promise<Metadata> {
  const shop = await loadShop(ref);
  // Inconnue, bloquée ou réseau en échec : aperçu de l'app, jamais une page vide dans Google
  if (!shop) return { ...smartBanner, robots: { index: false }, ...appShare(`/${kind}/${ref}`) };

  const path = shopPath(kind, shop);
  const item = itemId ? await loadItem(kind, shop, itemId) : null;
  const services = kind === 'services';
  const title = item ? `${item.name} — ${item.price}` : `${shop.name} — ${services ? 'services' : 'boutique en ligne'}`;
  const intro = shop.description
    ?? (services ? 'Voir les prestations, faire une demande ou prendre rendez-vous.' : 'Voir les produits et commander en ligne.');
  const description = item
    ? clip([`${services ? 'Proposé par' : 'Disponible chez'} ${shop.name}.`, item.description].filter(Boolean).join(' '), 160)
    : clip([intro, shop.address].filter(Boolean).join(' · '), 160);

  return {
    ...smartBanner,
    title: { absolute: item ? `${item.name} — ${shop.name}` : title },
    description,
    // Le lien d'un article ouvre la même page : une seule adresse pour Google
    alternates: { canonical: path },
    robots: { index: shop.listed, follow: true },
    ...shareMetadata({
      title, description,
      path: item ? `${path}?${services ? 'prestation' : 'produit'}=${item.id}` : path,
      image: cardPath(kind, shop, item),
      alt: item ? item.name : shop.name,
      siteName: 'ELM Boutique',
    }),
  };
}

function cardPath(kind: ShopKind, shop: ShareShop, item: ShareItem | null): string {
  return item
    ? `/apercu/${kind === 'services' ? 'prestation' : 'produit'}/${shop.id}_${item.id}/${version(shop.name, shop.logo, item.name, item.price, item.photo)}.jpg`
    : `/apercu/${kind}/${shop.id}/${version(shop.name, shop.logo, shop.address, shop.cover)}.jpg`;
}

/** Données structurées de la boutique pour Google ; null si elle n'est pas indexable */
export async function shopJsonLd(kind: ShopKind, ref: string): Promise<string | null> {
  const shop = await loadShop(ref);
  if (!shop?.listed) return null;
  const url = `https://www.elm-app.click${shopPath(kind, shop)}`;
  return JSON.stringify({
    '@context': 'https://schema.org',
    '@type': kind === 'services' ? 'LocalBusiness' : 'Store',
    '@id': url, url,
    name: shop.name,
    ...(shop.description ? { description: clip(shop.description, 300) } : {}),
    ...(shop.logo || shop.cover ? { image: shop.logo ?? shop.cover } : {}),
    ...(shop.phone ? { telephone: shop.phone } : {}),
    ...(shop.address ? { address: shop.address } : {}),
    // « < » échappé : un nom de boutique ne peut pas fermer la balise script
  }).replace(/</g, '\\u003c');
}
