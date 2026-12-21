import type { Metadata } from 'next';
import PublicServiceOrderClient from './PublicServiceOrderClient';
import { AppDownloadBanner } from '@/components/shared/AppDownloadBanner';
import { ShopJsonLd } from '@/components/shared/ShopJsonLd';
import { shopMetadata } from '@/lib/share/metadata';

// Aperçu du lien (nom, logo) relu toutes les 5 minutes
export const revalidate = 300;

export function generateMetadata({ params }: { params: { businessId: string } }): Promise<Metadata> {
  return shopMetadata('services', params.businessId);
}

export function generateStaticParams(): Array<{ businessId: string }> {
  return [{ businessId: 'demo' }];
}

export default function PublicServiceOrderPage({ params }: { params: { businessId: string } }) {
  return (
    <>
      <ShopJsonLd kind="services" shopRef={params.businessId} />
      <AppDownloadBanner />
      <PublicServiceOrderClient />
    </>
  );
}
