import { cn } from '@/lib/utils';

/**
 * Blocs de chargement « skeleton » (CLAUDE.md : skeleton states over spinners).
 * Le skeleton reproduit la silhouette du contenu attendu ; réserver le spinner
 * aux actions ponctuelles (bouton en cours d'envoi), pas au chargement de page.
 */
export function Skeleton({ className }: { className?: string }) {
  return <div className={cn('animate-pulse rounded-lg bg-surface-input', className)} aria-hidden />;
}

/** Quelques lignes de texte fantôme (la dernière plus courte). */
export function SkeletonText({ lines = 3, className }: { lines?: number; className?: string }) {
  return (
    <div className={cn('space-y-2', className)} aria-hidden>
      {Array.from({ length: lines }).map((_, i) => (
        <Skeleton key={i} className={cn('h-3.5', i === lines - 1 ? 'w-2/3' : 'w-full')} />
      ))}
    </div>
  );
}

/** Carte fantôme (liste de cartes, grilles produits, KPI…). */
export function SkeletonCard({ className }: { className?: string }) {
  return (
    <div className={cn('card p-4 space-y-3', className)} aria-hidden>
      <Skeleton className="h-4 w-1/3" />
      <SkeletonText lines={2} />
    </div>
  );
}

/** Lignes de tableau fantômes, à placer dans le <tbody>. */
export function SkeletonRows({ rows = 5, cols = 4 }: { rows?: number; cols?: number }) {
  return (
    <>
      {Array.from({ length: rows }).map((_, r) => (
        <tr key={r} className="border-b border-surface-border" aria-hidden>
          {Array.from({ length: cols }).map((_, c) => (
            <td key={c} className="px-4 py-3">
              <Skeleton className={cn('h-3.5', c === 0 ? 'w-3/4' : 'w-1/2')} />
            </td>
          ))}
        </tr>
      ))}
    </>
  );
}

/**
 * Chargement d'une page ou d'une liste, à la place d'un spinner centré.
 * `page` : en-tête + chiffres + lignes (zone de contenu entière) ;
 * `list` : quelques lignes (liste, onglet, panneau).
 */
export function LoadingSkeleton({ variant = 'list', rows, className }: {
  variant?: 'page' | 'list';
  rows?: number;
  className?: string;
}) {
  const lineCount = rows ?? (variant === 'page' ? 5 : 4);
  return (
    <div
      role="status"
      aria-live="polite"
      className={cn('w-full', variant === 'page' ? 'flex-1 p-4 md:p-6 space-y-5' : 'py-4 space-y-2', className)}
    >
      <span className="sr-only">Chargement…</span>
      {variant === 'page' && (
        <>
          <div className="flex items-center justify-between gap-4" aria-hidden>
            <Skeleton className="h-7 w-48" />
            <Skeleton className="h-10 w-32 rounded-xl" />
          </div>
          <div className="grid grid-cols-2 md:grid-cols-4 gap-3" aria-hidden>
            {Array.from({ length: 4 }).map((_, i) => <Skeleton key={i} className="h-20 rounded-xl" />)}
          </div>
        </>
      )}
      <div className="space-y-2" aria-hidden>
        {Array.from({ length: lineCount }).map((_, i) => (
          <div key={i} className="flex items-center gap-3 rounded-xl border border-surface-border bg-surface-card p-3">
            <Skeleton className="h-9 w-9 rounded-full shrink-0" />
            <div className="flex-1 space-y-2">
              <Skeleton className={cn('h-3.5', i % 2 ? 'w-1/2' : 'w-2/3')} />
              <Skeleton className="h-3 w-1/3" />
            </div>
            <Skeleton className="h-4 w-16 shrink-0" />
          </div>
        ))}
      </div>
    </div>
  );
}
