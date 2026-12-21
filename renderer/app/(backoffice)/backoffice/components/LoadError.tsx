import { AlertTriangle } from 'lucide-react';
import { Button, EmptyState } from '@/components/ui';

/** Échec de chargement : jamais une liste vide ni des zéros, qui se liraient comme de vraies données. */
export function LoadError({ onRetry, retrying = false }: { onRetry: () => void; retrying?: boolean }) {
  return (
    <EmptyState
      icon={AlertTriangle} title="Chargement impossible"
      description="Vérifiez la connexion, puis réessayez."
      action={<Button onClick={onRetry} loading={retrying}>Réessayer</Button>}
    />
  );
}
