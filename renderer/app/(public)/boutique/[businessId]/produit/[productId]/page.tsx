import type { Metadata } from 'next';
import { shopMetadata } from '@/lib/share/metadata';
import BoutiquePage from '../../page';

/**
 * Lien direct d'un produit, /boutique/<ref>?produit=<id> : next.config.js le sert par cette
 * page (l'adresse ne change pas) pour que son aperçu montre le produit. Lire ?produit= dans
 * la page elle-même la rendrait dynamique, ce que l'export de l'app de bureau refuse.
 */
export const revalidate = 300;

export function generateStaticParams(): Array<{ businessId: string; productId: string }> {
  return [{ businessId: 'boutique', productId: 'produit' }];
}

export function generateMetadata({ params }: { params: { businessId: string; productId: string } }): Promise<Metadata> {
  return shopMetadata('boutique', params.businessId, params.productId);
}

export default BoutiquePage;
