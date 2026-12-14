'use client';

import { useEffect } from 'react';
import { AlertTriangle, RefreshCw } from 'lucide-react';
import { Button } from '@/components/ui';
import { trackError } from '@/lib/analytics';

/**
 * Erreur d'affichage d'une page sans ErrorBoundary (boutique, suivi, connexion…).
 * Sans cet écran, Next.js affiche « Application error » et l'erreur n'est signalée nulle part :
 * React ne la transmet pas à `window.onerror`.
 */
export default function PageError({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  useEffect(() => {
    trackError('js', error.message || 'React render error', {
      name:    error.name,
      stack:   error.stack?.slice(0, 1500),
      digest:  error.digest,
      section: 'page',
    });
  }, [error]);

  return (
    <div className="min-h-screen bg-surface flex flex-col items-center justify-center gap-6 p-8 text-center">
      <div className="p-4 rounded-2xl bg-badge-error text-status-error">
        <AlertTriangle size={32} />
      </div>
      <div className="space-y-2 max-w-sm">
        <h1 className="text-lg font-bold text-content-primary">Cette page n&apos;a pas pu s&apos;afficher</h1>
        <p className="text-sm text-content-secondary">
          Le problème nous a été signalé. Réessayez, ou rechargez la page si cela continue.
        </p>
      </div>
      <Button size="lg" icon={<RefreshCw size={16} />} onClick={reset}>Réessayer</Button>
    </div>
  );
}
