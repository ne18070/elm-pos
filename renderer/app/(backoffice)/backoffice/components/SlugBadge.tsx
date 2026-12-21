import { AlertTriangle } from 'lucide-react';
import { cn } from '@/lib/utils';
import { CopyButton } from './CopyButton';

/** Slugs portés par plusieurs établissements (leurs pages publiques se confondent). */
export function findDuplicatedSlugs(businesses: { public_slug?: string | null }[]): Set<string> {
  const seen = new Set<string>();
  const duplicated = new Set<string>();
  for (const { public_slug: slug } of businesses) {
    if (!slug) continue;
    if (seen.has(slug)) duplicated.add(slug);
    seen.add(slug);
  }
  return duplicated;
}

export function SlugBadge({ slug, isDuplicate = false }: { slug: string | null | undefined; isDuplicate?: boolean }) {
  if (!slug) return <span className="text-[10px] text-content-muted italic">sans slug</span>;
  return (
    <div className="flex items-center gap-1 min-w-0">
      <span
        title={isDuplicate ? 'Slug en double' : undefined}
        className={cn(
          'text-[10px] font-mono px-1.5 py-0.5 rounded truncate max-w-[120px] border',
          isDuplicate
            ? 'text-status-error bg-badge-error border-status-error animate-pulse'
            : 'text-content-brand bg-badge-brand border-brand-800',
        )}
      >
        {isDuplicate && <AlertTriangle className="w-2.5 h-2.5 inline mr-1" />}
        {slug}
      </span>
      <CopyButton text={slug} className="shrink-0" />
    </div>
  );
}
