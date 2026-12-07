'use client';

import { useMemo, useState } from 'react';
import { Search, X } from 'lucide-react';
import {
  isVariantAllowed, isVariantAllowedGlobally, variantOverride, setVariantOverride,
} from '@services/supabase/resellers';
import type { VariantOverrides } from '@services/supabase/resellers';

interface ProductWithVariants {
  id: string;
  name: string;
  variants?: { id: string; name: string }[] | null;
}

interface Props {
  products: ProductWithVariants[];
  /** Règle générale du revendeur (clés de variantes désactivées). */
  disabledVariants: string[];
  overrides: VariantOverrides;
  onChange: (next: VariantOverrides) => void;
}

/**
 * Exceptions par produit à la règle générale des variantes d'un revendeur.
 * Affiche les produits ayant déjà une exception + ceux ajoutés par recherche ;
 * chaque interrupteur montre l'état effectif, et un écart à la règle générale
 * est signalé « Exception ».
 */
export function VariantExceptions({ products, disabledVariants, overrides, onChange }: Props) {
  const [search, setSearch] = useState('');
  const [added, setAdded] = useState<string[]>([]);

  const rules = { disabled_variants: disabledVariants, variant_overrides: overrides };
  const withVariants = useMemo(
    () => products.filter((p) => (p.variants?.length ?? 0) > 0),
    [products],
  );
  const byId = useMemo(() => new Map(withVariants.map((p) => [p.id, p])), [withVariants]);

  // Produits avec exception d'abord (ordre alphabétique), puis ceux ajoutés.
  const shown = useMemo(() => {
    const ids = Object.keys(overrides).filter((id) => byId.has(id));
    ids.sort((a, b) => byId.get(a)!.name.localeCompare(byId.get(b)!.name, 'fr'));
    for (const id of added) if (!ids.includes(id) && byId.has(id)) ids.push(id);
    return ids.map((id) => byId.get(id)!);
  }, [overrides, added, byId]);

  const matches = useMemo(() => {
    const s = search.trim().toLowerCase();
    if (!s) return [];
    const shownIds = new Set(shown.map((p) => p.id));
    return withVariants
      .filter((p) => !shownIds.has(p.id) && p.name.toLowerCase().includes(s))
      .slice(0, 6);
  }, [search, withVariants, shown]);

  if (withVariants.length === 0) return null;

  function toggle(p: ProductWithVariants, variantName: string) {
    const allowed = isVariantAllowed(rules, p.id, variantName);
    onChange(setVariantOverride(rules, p.id, variantName, !allowed));
  }

  function clearProduct(id: string) {
    const next = { ...overrides };
    delete next[id];
    onChange(next);
    setAdded((a) => a.filter((x) => x !== id));
  }

  return (
    <div>
      <label className="label">Exceptions par produit</label>
      <p className="text-xs text-content-muted mb-2">
        Pour proposer ou retirer une variante sur un produit précis, sans changer la règle ci-dessus.
      </p>

      <div className="relative">
        <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-muted pointer-events-none" />
        <input
          className="input pl-9"
          value={search}
          onChange={(e) => setSearch(e.target.value)}
          placeholder="Ajouter un produit…"
          aria-label="Rechercher un produit à variantes"
        />
        {matches.length > 0 && (
          <div className="absolute left-0 right-0 top-full mt-1 z-20 bg-surface-card border border-surface-border rounded-xl shadow-2xl overflow-hidden">
            {matches.map((p) => (
              <button
                key={p.id}
                type="button"
                onClick={() => { setAdded((a) => [...a, p.id]); setSearch(''); }}
                className="w-full min-h-[44px] flex items-center justify-between gap-3 px-3 text-left hover:bg-surface-hover"
              >
                <span className="text-sm text-content-primary truncate">{p.name}</span>
                <span className="text-xs text-content-muted shrink-0">
                  {p.variants!.length} variante{p.variants!.length > 1 ? 's' : ''}
                </span>
              </button>
            ))}
          </div>
        )}
      </div>

      {shown.length > 0 && (
        <div className="space-y-2 mt-3">
          {shown.map((p) => (
            <div key={p.id} className="rounded-xl border border-surface-border p-3 space-y-2">
              <div className="flex items-center justify-between gap-2">
                <p className="text-sm font-semibold text-content-primary truncate">{p.name}</p>
                <button
                  type="button"
                  onClick={() => clearProduct(p.id)}
                  className="p-2 -m-1 rounded-lg text-content-muted hover:text-status-error hover:bg-surface-hover"
                  title="Retirer les exceptions de ce produit"
                  aria-label={`Retirer les exceptions de ${p.name}`}
                >
                  <X className="w-4 h-4" />
                </button>
              </div>
              <div className="flex flex-wrap gap-2">
                {(p.variants ?? []).map((v) => {
                  const on = isVariantAllowed(rules, p.id, v.name);
                  const isException = variantOverride(rules, p.id, v.name) !== undefined
                    && on !== isVariantAllowedGlobally(rules, v.name);
                  return (
                    <button
                      key={v.id}
                      type="button"
                      role="switch"
                      aria-checked={on}
                      onClick={() => toggle(p, v.name)}
                      className={`min-h-[44px] px-3 rounded-xl border text-sm flex items-center gap-2 transition-colors ${
                        on
                          ? 'border-brand-600 bg-badge-brand text-content-brand'
                          : 'border-surface-border text-content-muted'
                      }`}
                    >
                      <span className={on ? '' : 'line-through'}>{v.name}</span>
                      {isException && (
                        <span className="text-[10px] font-semibold px-1.5 py-0.5 rounded-full bg-badge-warning text-status-warning">
                          Exception
                        </span>
                      )}
                    </button>
                  );
                })}
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
