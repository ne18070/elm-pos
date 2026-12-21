import type { ReactNode } from 'react';
import { RefreshCw, Search } from 'lucide-react';

/** En-tête d'une page du backoffice : titre, phrase d'aide, actions à droite. */
export function PageHeader({ title, description, children }: {
  title: string;
  description?: ReactNode;
  children?: ReactNode;
}) {
  return (
    <div className="flex flex-col md:flex-row md:items-center justify-between gap-4">
      <div>
        <h1 className="text-2xl font-black text-content-primary tracking-tight uppercase">{title}</h1>
        {description && <p className="text-content-muted text-sm mt-1">{description}</p>}
      </div>
      {children && <div className="flex items-center gap-3 shrink-0">{children}</div>}
    </div>
  );
}

export function SearchField({ value, onChange, placeholder }: {
  value: string;
  onChange: (value: string) => void;
  placeholder: string;
}) {
  return (
    <div className="relative flex-1 md:flex-none">
      <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-muted" />
      <input
        type="text"
        aria-label={placeholder}
        placeholder={placeholder}
        value={value}
        onChange={(e) => onChange(e.target.value)}
        className="bg-surface-card border border-surface-border rounded-xl pl-10 pr-4 h-11 text-sm focus:ring-1 focus:ring-brand-500 w-full md:w-64 transition-all"
      />
    </div>
  );
}

export function RefreshButton({ loading = false, onClick }: { loading?: boolean; onClick: () => void }) {
  return (
    <button type="button" onClick={onClick} className="btn-secondary h-11 px-4 flex items-center gap-2">
      <RefreshCw className={loading ? 'animate-spin' : ''} size={16} />
      <span>Actualiser</span>
    </button>
  );
}
