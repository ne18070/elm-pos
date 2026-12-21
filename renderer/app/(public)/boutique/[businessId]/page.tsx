import dynamic from 'next/dynamic';
import type { Metadata } from 'next';
import { ShopJsonLd } from '@/components/shared/ShopJsonLd';
import { shopMetadata } from '@/lib/share/metadata';

const BoutiqueClient = dynamic(() => import('./BoutiqueClient'), { ssr: false });

// Aperçu du lien (nom, photo) relu toutes les 5 minutes
export const revalidate = 300;

export function generateStaticParams(): Array<{ businessId: string }> {
  return [{ businessId: 'boutique' }];
}

export function generateMetadata({ params }: { params: { businessId: string } }): Promise<Metadata> {
  return shopMetadata('boutique', params.businessId);
}

export default function Page({ params }: { params: { businessId: string } }) {
  return (
    <>
      <ShopJsonLd kind="boutique" shopRef={params.businessId} />
      <BoutiqueClient />
    </>
  );
}
