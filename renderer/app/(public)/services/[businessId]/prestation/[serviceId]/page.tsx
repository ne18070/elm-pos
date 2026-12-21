import type { Metadata } from 'next';
import { shopMetadata } from '@/lib/share/metadata';
import ServicesPage from '../../page';

/** Lien direct d'une prestation, /services/<ref>?prestation=<id> — voir boutique/[businessId]/produit */
export const revalidate = 300;

export function generateStaticParams(): Array<{ businessId: string; serviceId: string }> {
  return [{ businessId: 'demo', serviceId: 'prestation' }];
}

export function generateMetadata({ params }: { params: { businessId: string; serviceId: string } }): Promise<Metadata> {
  return shopMetadata('services', params.businessId, params.serviceId);
}

export default ServicesPage;
