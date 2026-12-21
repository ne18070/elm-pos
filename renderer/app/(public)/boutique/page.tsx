import dynamic from 'next/dynamic';
import type { Metadata } from 'next';
import { appShare } from '@/lib/share/metadata';
import { AppDownloadBanner } from '@/components/shared/AppDownloadBanner';

// Accueil web « Mes boutiques » (/boutique)
const BoutiqueHome = dynamic(() => import('./BoutiqueHome'), { ssr: false });

export const metadata: Metadata = {
  title: { absolute: 'Mes boutiques — ELM Boutique' },
  description: 'Retrouvez vos boutiques et commandez en ligne.',
  alternates: { canonical: '/boutique' },
  ...appShare('/boutique'),
};

export default function Page() {
  return (
    <>
      <AppDownloadBanner />
      <BoutiqueHome />
    </>
  );
}
