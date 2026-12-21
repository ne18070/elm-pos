'use client';

import { useState } from 'react';
import { RefreshCw, Store, Trash2, X } from 'lucide-react';

/** Suppression définitive d'une organisation ou d'un établissement. `onDelete` lève en cas de refus. */
export function DeleteStructureModal({ title, name, businesses, accountNote, onDelete, onClose }: {
  title: string;
  name: string;
  businesses: { id: string; name: string }[];
  /** Ce que devient le compte du propriétaire */
  accountNote?: string;
  onDelete: () => Promise<void>;
  onClose: () => void;
}) {
  const [deleting, setDeleting] = useState(false);
  const [err, setErr]           = useState<string | null>(null);

  async function handleDelete() {
    setDeleting(true);
    setErr(null);
    try {
      await onDelete();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : 'Erreur lors de la suppression');
      setDeleting(false);
    }
  }

  return (
    <div className="fixed inset-0 z-50 bg-black/60 flex items-center justify-center p-4">
      <div role="dialog" aria-modal="true" aria-label={title}
        className="bg-surface-card rounded-2xl shadow-xl w-full max-w-sm border border-status-error/30">
        <div className="flex items-center gap-3 p-5 border-b border-surface-border">
          <div className="p-2 rounded-xl bg-badge-error text-status-error shrink-0">
            <Trash2 className="w-5 h-5" />
          </div>
          <div className="flex-1">
            <p className="font-semibold text-content-primary">{title}</p>
            <p className="text-xs text-content-muted mt-0.5">Action irréversible</p>
          </div>
          <button type="button" onClick={onClose} className="text-content-secondary hover:text-content-primary" aria-label="Fermer">
            <X className="w-5 h-5" />
          </button>
        </div>

        <div className="p-5 space-y-4">
          <p className="text-sm text-content-secondary">
            Vous allez supprimer <span className="font-bold text-content-primary">{name}</span>
            {businesses.length > 0 && (
              <> et ses <span className="font-bold text-status-error">{businesses.length} établissement{businesses.length > 1 ? 's' : ''}</span></>
            )}.
          </p>
          <p className="text-xs text-content-muted bg-badge-error border border-status-error/20 rounded-xl px-3 py-2">
            Toutes les données (commandes, produits, membres, abonnements) seront définitivement supprimées.
            {accountNote && ` ${accountNote}`}
          </p>
          {businesses.length > 0 && (
            <div className="text-xs text-content-muted space-y-1">
              {businesses.map((b) => (
                <p key={b.id} className="flex items-center gap-2"><Store className="w-3 h-3 shrink-0" />{b.name}</p>
              ))}
            </div>
          )}
          {err && <p role="alert" className="text-xs text-status-error font-medium">{err}</p>}
        </div>

        <div className="flex gap-2 p-4 border-t border-surface-border">
          <button type="button" onClick={onClose} className="btn-secondary flex-1 text-sm h-11">Annuler</button>
          <button type="button" onClick={handleDelete} disabled={deleting}
            className="flex-1 flex items-center justify-center gap-2 px-4 h-11 rounded-xl bg-status-error text-white text-sm font-bold hover:opacity-90 disabled:opacity-50 transition-all">
            {deleting
              ? <><RefreshCw className="w-4 h-4 animate-spin" /> Suppression…</>
              : <><Trash2 className="w-4 h-4" /> Supprimer</>}
          </button>
        </div>
      </div>
    </div>
  );
}
