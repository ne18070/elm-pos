import dynamic from 'next/dynamic';
import type { Metadata } from 'next';
import { appShare } from '@/lib/share/metadata';

// Page personnelle (jeton du client dans l'adresse) : jamais dans Google
export const metadata: Metadata = {
  title: { absolute: 'Votre commande — ELM Boutique' },
  robots: { index: false, follow: false },
  ...appShare('/boutique'),
};

const ConfirmationClient = dynamic(() => import('./ConfirmationClient'), { ssr: false });

export function generateStaticParams(): Array<{ businessId: string; orderId: string }> {
  return [{ businessId: 'boutique', orderId: 'confirmation' }];
}

export default function Page() {
  return <ConfirmationClient />;
}