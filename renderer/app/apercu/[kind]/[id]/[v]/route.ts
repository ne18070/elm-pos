import { appCard, elmCard, itemCard, shopCard } from '@/lib/share/card';
import { isStaticExport, loadItem, loadShop } from '@/lib/share/data';
import { DESIGN } from '@/lib/share/metadata';

/**
 * Vignettes des liens partagés : /apercu/<kind>/<id>/<version>.jpg. Hors de /api, que
 * robots.txt interdit aux robots de Facebook et Google. La version ne sert qu'à changer
 * d'adresse quand le contenu change (lib/share/metadata.ts).
 *
 * Sous Windows, next/og 14 échoue (« Invalid URL ») : les vignettes ne se dessinent que
 * sous Linux (Vercel), d'où l'absence de rendu au build local.
 */
export const runtime = 'nodejs';
export const revalidate = 86400;

export function generateStaticParams() {
  if (isStaticExport) return [{ kind: 'elm', id: 'site', v: 'vide' }]; // l'export exige une page
  if (process.platform === 'win32') return [];
  return [
    { kind: 'elm', id: 'site', v: `${DESIGN}.jpg` },
    { kind: 'app', id: 'telecharger', v: `${DESIGN}.jpg` },
  ];
}

export async function GET(_req: Request, { params }: { params: { kind: string; id: string; v: string } }) {
  if (isStaticExport) return new Response('');
  const { kind, id } = params;
  if (kind === 'elm') return elmCard();
  if (kind === 'app') return appCard();
  const [shopId, itemId] = id.split('_');
  const shop = await loadShop(shopId);
  if (shop && (kind === 'boutique' || kind === 'services')) return shopCard(shop, kind === 'services');
  if (shop && itemId && (kind === 'produit' || kind === 'prestation')) {
    const item = await loadItem(kind === 'produit' ? 'boutique' : 'services', shop, itemId);
    if (item) return itemCard(shop, item);
  }
  // Une erreur, pas un 404 : la réponse serait gardée un jour, même si c'est le réseau qui a échoué
  throw new Error(`Vignette introuvable : ${kind}/${id}`);
}
