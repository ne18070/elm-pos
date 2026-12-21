import { ChevronLeft, ChevronRight } from 'lucide-react';

const BUTTON = 'w-11 h-11 flex items-center justify-center rounded-xl bg-surface-card border border-surface-border disabled:opacity-20 transition-all hover:text-content-primary';

/** Bas de liste. `label` : ce qui est compté, au pluriel (« abonnements »). */
export function Pagination({ total, page, pageSize, label, onChange }: {
  total: number;
  page: number;
  pageSize: number;
  label: string;
  onChange: (page: number) => void;
}) {
  const pages = Math.ceil(total / pageSize);
  if (pages <= 1) return null;
  return (
    <div className="flex items-center justify-between px-6 py-4 border-t border-surface-border text-sm text-content-muted font-bold uppercase tracking-widest">
      <span>{total} {label}</span>
      <div className="flex items-center gap-2">
        <button type="button" aria-label="Page précédente" onClick={() => onChange(page - 1)} disabled={page === 1} className={BUTTON}>
          <ChevronLeft className="w-4 h-4" />
        </button>
        <span className="text-content-primary px-4">Page {page} / {pages}</span>
        <button type="button" aria-label="Page suivante" onClick={() => onChange(page + 1)} disabled={page === pages} className={BUTTON}>
          <ChevronRight className="w-4 h-4" />
        </button>
      </div>
    </div>
  );
}
