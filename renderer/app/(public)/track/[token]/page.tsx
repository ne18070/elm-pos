import dynamic from 'next/dynamic';
import type { Metadata } from 'next';
import { APP_CARD, shareMetadata } from '@/lib/share/metadata';
import { AppDownloadBanner } from '@/components/shared/AppDownloadBanner';

// On utilise un import dynamique avec ssr: false pour s'assurer que 
// la vue de suivi s'exécute uniquement côté client (navigateur).
const PublicTrackingView = dynamic(() => import('./PublicTrackingView'), { ssr: false });

// Lien personnel envoyé au client : jamais dans Google, et rien de sa demande dans l'aperçu
export const metadata: Metadata = {
  title: { absolute: 'Suivi de votre demande — ELM Boutique' },
  robots: { index: false, follow: false },
  ...shareMetadata({
    title: 'Suivi de votre demande',
    description: 'Voyez où en est votre demande, à tout moment.',
    path: '/boutique', image: APP_CARD, alt: 'ELM Boutique', siteName: 'ELM Boutique',
  }),
};

// Indispensable pour le "next export" : génère une page statique "témoin".
// En production/Electron, toutes les routes /track/* seront servies par ce fichier.
export function generateStaticParams(): Array<{ token: string }> {
  return [{ token: 'view' }];
}

export default function Page() {
  return (
    <>
      <AppDownloadBanner />
      <PublicTrackingView />
    </>
  );
}
