import type { Metadata } from 'next';
import dynamic from 'next/dynamic';
import { appShare } from '@/lib/share/metadata';

export const metadata: Metadata = {
  title: "Télécharger l'app ELM Boutique",
  description: 'Commandez auprès des boutiques et services ELM depuis votre téléphone.',
  alternates: { canonical: 'https://www.elm-app.click/telecharger' },
  ...appShare('/telecharger'),
};

// Lien à partager pour installer l'app Android : fiche Google Play, APK en secours
const DownloadClient = dynamic(() => import('./DownloadClient'), { ssr: false });

export default function Page() {
  return <DownloadClient />;
}
