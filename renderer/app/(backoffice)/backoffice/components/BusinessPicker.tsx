'use client';

import { useEffect, useState } from 'react';
import { Store, X } from 'lucide-react';
import { Input } from '@/components/ui';
import { searchBusinesses, type BusinessOption } from '@services/supabase/support-cases';

/** Choix d'un établissement par son nom (recherche à la frappe). */
export function BusinessPicker({ value, onChange, label }: {
  value: BusinessOption | null;
  onChange: (next: BusinessOption | null) => void;
  label: string;
}) {
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<BusinessOption[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    setResults(null);
    setFailed(false);
    if (query.trim().length < 2) return;
    let stale = false;
    const timer = setTimeout(() => {
      searchBusinesses(query)
        .then((rows) => { if (!stale) setResults(rows); })
        .catch(() => { if (!stale) setFailed(true); });
    }, 300);
    return () => { stale = true; clearTimeout(timer); };
  }, [query]);

  if (value) {
    return (
      <div>
        <p className="label">{label}</p>
        <div className="input flex items-center gap-2 min-h-[44px]">
          <Store className="w-4 h-4 text-content-brand shrink-0" />
          <span className="flex-1 truncate text-content-primary">{value.name}</span>
          <button
            type="button" onClick={() => { setQuery(''); onChange(null); }} aria-label="Retirer l’établissement"
            className="p-2 -mr-2 text-content-muted hover:text-content-primary"
          >
            <X className="w-4 h-4" />
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="relative">
      <Input
        label={label} value={query} onChange={(e) => setQuery(e.target.value)}
        placeholder="Nom de l’établissement" className="min-h-[44px]" autoComplete="off"
        error={failed ? 'Recherche impossible. Réessayez.' : undefined}
      />
      {results && (
        <ul className="absolute z-20 left-0 right-0 mt-1 bg-surface-card border border-surface-border rounded-xl shadow-2xl overflow-hidden">
          {results.length === 0 && (
            <li className="px-4 py-3 text-sm text-content-muted">Aucun établissement à ce nom.</li>
          )}
          {results.map((b) => (
            <li key={b.id}>
              <button
                type="button" onClick={() => onChange(b)}
                className="w-full text-left px-4 py-3 text-sm text-content-primary hover:bg-surface-hover"
              >
                {b.name}
                {b.phone && <span className="text-content-muted"> · {b.phone}</span>}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
