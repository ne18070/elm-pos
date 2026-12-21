'use client';

import { useState } from 'react';
import { ToggleLeft, ToggleRight, X } from 'lucide-react';
import { updateBusinessConfig, type BusinessMonitorRow } from '@services/supabase/monitoring';
import type { AppModule, BusinessTypeWithModules } from '@services/supabase/business-config';
import { cn } from '@/lib/utils';

/** Slug, types et modules d'un établissement. */
export function BusinessConfigModal({
  row,
  allTypes,
  allModules,
  onClose,
  onSaved,
}: {
  row:        BusinessMonitorRow;
  allTypes:   BusinessTypeWithModules[];
  allModules: AppModule[];
  onClose:    () => void;
  onSaved:    (businessId: string, types: string[], features: string[], publicSlug: string) => void;
}) {
  const [bizTypes, setBizTypes] = useState<string[]>(row.business_types);
  const [features, setFeatures] = useState<string[]>(row.features);
  const [publicSlug, setPublicSlug] = useState<string>(row.public_slug ?? '');
  const [saving, setSaving]     = useState(false);
  const [err, setErr]           = useState<string | null>(null);

  function toggleType(id: string) {
    const wasSelected = bizTypes.includes(id);
    setBizTypes((prev) => wasSelected ? prev.filter((t) => t !== id) : [...prev, id]);
    if (!wasSelected) {
      const typeInfo = allTypes.find((t) => t.id === id);
      if (typeInfo) {
        const defaults = typeInfo.modules.filter((m) => m.is_default).map((m) => m.module_id);
        setFeatures((prev) => Array.from(new Set([...prev, ...defaults])));
      }
    }
  }

  function toggleFeature(id: string) {
    setFeatures((prev) => prev.includes(id) ? prev.filter((f) => f !== id) : [...prev, id]);
  }

  async function handleSave() {
    setSaving(true);
    setErr(null);
    try {
      await updateBusinessConfig(row.business_id, bizTypes, features, publicSlug || undefined);
      onSaved(row.business_id, bizTypes, features, publicSlug);
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : 'Erreur');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="fixed inset-0 z-50 bg-black/60 flex items-center justify-center p-4">
      <div className="bg-surface-card rounded-2xl shadow-xl w-full max-w-md flex flex-col max-h-[90vh]">
        <div className="flex items-center justify-between p-5 border-b border-surface-border shrink-0">
          <div>
            <p className="text-content-primary font-semibold">{row.business_name}</p>
            <p className="text-xs text-content-secondary mt-0.5">Configuration établissement</p>
          </div>
          <button onClick={onClose} className="text-content-secondary hover:text-content-primary transition-colors">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="overflow-y-auto flex-1 p-4 space-y-5">
          {/* Public Slug */}
          <div>
            <p className="text-xs font-semibold text-content-secondary uppercase tracking-wider mb-2">
              Identifiant public (Slug)
            </p>
            <input 
              value={publicSlug}
              onChange={(e) => setPublicSlug(e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, '-'))}
              placeholder="identifiant-unique"
              className="input h-10 text-sm font-mono"
            />
            <p className="text-[10px] text-content-muted mt-1.5">
              Sert d&apos;URL pour les pages publiques. Caractères autorisés : a-z, 0-9 et tirets.
            </p>
          </div>

          {/* Types */}
          <div>
            <p className="text-xs font-semibold text-content-secondary uppercase tracking-wider mb-2">
              Types d&apos;établissement
            </p>
            <div className="grid grid-cols-2 gap-2">
              {allTypes.map((t) => {
                const active = bizTypes.includes(t.id);
                return (
                  <button
                    key={t.id}
                    onClick={() => toggleType(t.id)}
                    className={cn(
                      'p-3 rounded-xl border-2 text-left transition-all flex items-center gap-2',
                      active ? 'border-brand-600 bg-badge-brand' : 'border-surface-border bg-surface-input/30 hover:border-surface-border'
                    )}
                  >
                    {active
                      ? <ToggleRight className="w-4 h-4 text-content-brand shrink-0" />
                      : <ToggleLeft  className="w-4 h-4 text-content-muted shrink-0" />}
                    <p className={cn('text-sm font-medium', active ? 'text-content-brand' : 'text-content-primary')}>
                      {t.label}
                    </p>
                  </button>
                );
              })}
            </div>
          </div>

          {/* Modules */}
          <div>
            <p className="text-xs font-semibold text-content-secondary uppercase tracking-wider mb-2">
              Modules actifs
              <span className="text-content-muted font-normal normal-case ml-1">- le client verra uniquement ceux activés ici</span>
            </p>
            <div className="space-y-2">
              {allModules.map((m) => {
                const enabled = features.includes(m.id);
                return (
                  <button
                    key={m.id}
                    onClick={() => toggleFeature(m.id)}
                    className={cn(
                      'w-full flex items-center gap-3 p-3 rounded-xl border-2 text-left transition-all',
                      enabled ? 'border-brand-600 bg-badge-brand' : 'border-surface-border bg-surface-input/30 hover:border-surface-border'
                    )}
                  >
                    {enabled
                      ? <ToggleRight className="w-6 h-6 text-content-brand shrink-0" />
                      : <ToggleLeft  className="w-6 h-6 text-content-muted shrink-0" />}
                    <div>
                      <p className={cn('text-sm font-medium', enabled ? 'text-content-brand' : 'text-content-secondary')}>{m.label}</p>
                      {m.description && <p className="text-xs text-content-muted">{m.description}</p>}
                    </div>
                  </button>
                );
              })}
            </div>
          </div>
        </div>

        <div className="flex items-center justify-between gap-3 p-4 border-t border-surface-border shrink-0">
          {err && <p className="text-xs text-status-error flex-1">{err}</p>}
          <div className="flex gap-2 ml-auto">
            <button onClick={onClose} className="btn-secondary text-sm">Annuler</button>
            <button onClick={handleSave} disabled={saving} className="btn-primary text-sm disabled:opacity-50">
              {saving ? 'Enregistrement…' : 'Enregistrer'}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
