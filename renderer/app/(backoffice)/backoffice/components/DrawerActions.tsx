import { Loader2 } from 'lucide-react';
import { cn } from '@/lib/utils';

/** Pied d'un SideDrawer : Annuler + action. `form` : id du formulaire à envoyer. */
export function DrawerActions({ confirmLabel, onCancel, onConfirm, form, loading = false, danger = false }: {
  confirmLabel: string;
  onCancel: () => void;
  onConfirm?: () => void;
  form?: string;
  loading?: boolean;
  danger?: boolean;
}) {
  const base = 'flex-1 h-12 font-black uppercase tracking-widest text-xs';
  return (
    <div className="flex gap-4">
      <button type="button" onClick={onCancel} className={cn('btn-secondary', base)}>Annuler</button>
      <button
        type={form ? 'submit' : 'button'}
        form={form}
        onClick={onConfirm}
        disabled={loading}
        className={cn(danger ? 'btn-danger' : 'btn-primary shadow-xl shadow-brand-500/20', base, 'flex items-center justify-center gap-2')}
      >
        {loading && <Loader2 size={16} className="animate-spin" />} {confirmLabel}
      </button>
    </div>
  );
}
