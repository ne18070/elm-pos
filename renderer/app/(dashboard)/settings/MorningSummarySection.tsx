'use client';

import { useCallback, useEffect, useState } from 'react';
import { Smartphone } from 'lucide-react';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { Button, Skeleton } from '@/components/ui';
import { cn } from '@/lib/utils';
import { getMorningSummaryEnabled, setMorningSummary } from '@services/supabase/morning-summary';

/**
 * Paramètres › Résumé du matin (migration 260) : la notification envoyée vers 8 h sur
 * l'app ELM Boutique. Même réglage que l'écran Notifications de l'espace partenaire,
 * ici pour les versions de l'app qui ne l'ont pas encore (1.3.0). Personnel : il ne
 * change rien pour les autres membres de l'équipe.
 */
export function MorningSummarySection() {
  const { business } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const businessId = business?.id;

  // undefined : chargement ; null : réglage indisponible (migration absente)
  const [enabled, setEnabled] = useState<boolean | null | undefined>(undefined);
  const [loadError, setLoadError] = useState(false);
  const [saving, setSaving] = useState(false);

  const load = useCallback(async () => {
    if (!businessId) return;
    setLoadError(false);
    setEnabled(undefined);
    try {
      setEnabled(await getMorningSummaryEnabled(businessId));
    } catch {
      setLoadError(true);
    }
  }, [businessId]);

  useEffect(() => { load(); }, [load]);

  async function toggle() {
    if (!businessId || enabled == null || saving) return;
    const next = !enabled;
    setEnabled(next);
    setSaving(true);
    try {
      const saved = await setMorningSummary(businessId, next);
      setEnabled(saved);
      success(saved ? 'Résumé du matin activé' : 'Résumé du matin désactivé');
    } catch {
      setEnabled(!next);
      notifError('Réglage non enregistré. Vérifiez votre connexion et réessayez.');
    } finally {
      setSaving(false);
    }
  }

  if (loadError) {
    return (
      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-content-secondary">Impossible de lire ce réglage. Vérifiez votre connexion.</p>
        <Button variant="secondary" onClick={load}>Réessayer</Button>
      </div>
    );
  }
  if (enabled === undefined) return <Skeleton className="h-16 w-full rounded-xl" />;
  if (enabled === null) {
    return <p className="text-sm text-content-secondary">Ce réglage n’est pas encore disponible.</p>;
  }

  return (
    <div className="space-y-4">
      <button
        type="button"
        role="switch"
        aria-checked={enabled}
        onClick={toggle}
        disabled={saving}
        className="w-full min-h-11 flex items-center justify-between gap-4 text-left rounded-xl p-3 -m-3 hover:bg-surface-hover/50 transition-colors disabled:opacity-60"
      >
        <span>
          <span className="block text-sm font-bold text-content-primary">Recevoir le résumé du matin</span>
          <span className="block text-xs text-content-secondary mt-1">
            Vers 8 h : les ventes d’hier, ce qui attend {business?.name ?? 'votre établissement'}, et un produit ou une
            prestation « À la une » à partager en statut WhatsApp.
          </span>
        </span>
        <span
          aria-hidden
          className={cn(
            'relative inline-flex h-6 w-11 shrink-0 items-center rounded-full border transition-colors',
            enabled ? 'bg-brand-600 border-brand-600' : 'bg-surface-input border-surface-border',
          )}
        >
          <span
            className={cn(
              'inline-block h-4 w-4 rounded-full shadow transition-transform',
              enabled ? 'translate-x-6 bg-white' : 'translate-x-1 bg-content-muted',
            )}
          />
        </span>
      </button>

      <p className="flex items-start gap-2 text-xs text-content-muted">
        <Smartphone className="w-4 h-4 shrink-0 mt-px" />
        <span>
          Envoyé sur l’app ELM Boutique, aux téléphones où l’espace partenaire est ouvert sur cet établissement.
          Réglage personnel : il ne change rien pour le reste de l’équipe.
        </span>
      </p>
    </div>
  );
}
