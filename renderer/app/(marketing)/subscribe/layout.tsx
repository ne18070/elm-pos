import type { Metadata } from 'next';
import { ELM_CARD, shareMetadata } from '@/lib/share/metadata';

export const metadata: Metadata = {
  title: 'Essai gratuit 7 jours — Démarrez votre espace',
  description:
    'Créez votre compte ELM APP gratuitement. Caisse, stocks, comptabilité et livraisons pour votre commerce. Sans engagement, sans carte bancaire.',
  alternates: {
    canonical: 'https://www.elm-app.click/subscribe',
  },
  ...shareMetadata({
    title: 'Essai gratuit 7 jours — ELM',
    description: 'Démarrez gratuitement. Caisse, stocks, comptabilité OHADA pour votre commerce au Sénégal.',
    path: '/subscribe', image: ELM_CARD, alt: 'ELM — essai gratuit 7 jours',
  }),
};

export default function SubscribeLayout({ children }: { children: React.ReactNode }) {
  return <>{children}</>;
}
