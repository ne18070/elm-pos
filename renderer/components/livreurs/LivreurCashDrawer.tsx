'use client';

import { useCallback, useEffect, useState } from 'react';
import { Banknote } from 'lucide-react';
import { Button, EmptyState, Input, SkeletonRows } from '@/components/ui';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { confirmAsync } from '@/components/shared/ConfirmDialog';
import { toUserError } from '@/lib/user-error';
import { formatCurrency, formatDate } from '@/lib/utils';
import { useNotificationStore } from '@/store/notifications';
import {
  getLivreurCash, requalifyLivreurPayment, settleLivreurCash, type LivreurCash, type LivreurCashEntry,
} from '@services/supabase/livreur-cash';

/** Mêmes textes que l'appli (LivreurCashEntry.label, buyer_app/lib/partner/livreur_cash.dart) */
function livreurCashLabel(e: LivreurCashEntry): string {
  switch (e.kind) {
    case 'collected': return ['Encaissé', e.order_label, e.note].filter(Boolean).join(' · ');
    case 'declared':  return [`Déclaré : ${e.note?.toLowerCase() ?? 'autre paiement'}`, e.order_label].filter(Boolean).join(' · ');
    case 'remitted':  return ['Remis à la boutique', e.actor_name && `reçu par ${e.actor_name}`].filter(Boolean).join(' · ');
    default:          return ['Corrigé', e.note].filter(Boolean).join(' · ');
  }
}

interface Props {
  businessId: string;
  currency: string;
  /** Livreur choisi par la boutique ; null : le livreur connecté voit le sien */
  livreurId: string | null;
  /** Correction sans argent reçu : responsables seulement */
  canCorrect?: boolean;
  onClose: () => void;
  onChanged?: () => void;
}

/** Compte d'un livreur (migration 219) : espèces encaissées, remises, reste à remettre. */
export function LivreurCashDrawer({ businessId, currency, livreurId, canCorrect = false, onClose, onChanged }: Props) {
  const { success, error: notifError } = useNotificationStore();
  const [cash, setCash] = useState<LivreurCash | null>(null);
  const [loadError, setLoadError] = useState('');
  const [amount, setAmount] = useState('');
  const [correction, setCorrection] = useState(false);
  const [reason, setReason] = useState('');
  const [saving, setSaving] = useState(false);

  const load = useCallback(async () => {
    try {
      const fresh = await getLivreurCash(businessId, livreurId);
      setCash(fresh);
      setAmount(fresh && fresh.balance > 0 ? String(fresh.balance) : '');
      setLoadError(fresh ? '' : 'Compte livreur introuvable.');
    } catch (err) {
      setLoadError(toUserError(err));
    }
  }, [businessId, livreurId]);
  useEffect(() => { load(); }, [load]);

  const fmt     = (n: number) => formatCurrency(n, currency);
  const value   = amount.trim() ? Number(amount) : NaN;
  const tooHigh = !!cash && value > cash.balance;
  const valid   = value > 0 && !tooHigh && (!correction || !!reason.trim());

  async function settle() {
    if (!cash || !valid || saving) return;
    setSaving(true);
    try {
      await settleLivreurCash(cash, value, correction ? reason.trim() : undefined);
      success(correction ? 'Correction enregistrée' : 'Argent reçu enregistré');
      setCorrection(false);
      setReason('');
      onChanged?.();
    } catch (err) {
      notifError(toUserError(err));
    }
    // Relu même après un refus : le montant a pu changer entre-temps
    await load();
    setSaving(false);
  }

  async function requalify(e: LivreurCashEntry) {
    if (saving) return;
    if (!(await confirmAsync(`Le livreur a reçu ${fmt(e.amount)} en espèces ? Ce montant sera ajouté à ce qu'il doit vous remettre, et le paiement de la commande corrigé.`))) return;
    setSaving(true);
    try {
      await requalifyLivreurPayment(e.id);
      success('Paiement corrigé : compté en espèces');
      onChanged?.();
    } catch (err) {
      notifError(toUserError(err));
    }
    await load();
    setSaving(false);
  }

  return (
    <SideDrawer isOpen onClose={onClose} maxWidth="max-w-md"
      title={livreurId ? (cash?.name ?? 'Livreur') : 'Argent à remettre'}>
      {!cash ? (
        loadError
          ? <div className="space-y-3"><p className="text-sm text-status-error">{loadError}</p><Button onClick={load}>Réessayer</Button></div>
          : <SkeletonRows />
      ) : (
        <div className="space-y-5">
          <div>
            <p className="text-sm text-content-secondary">{livreurId ? 'À recevoir' : 'À remettre à la boutique'}</p>
            <p className="text-3xl font-bold text-content-primary">{fmt(cash.balance)}</p>
            <p className="text-xs text-content-muted">
              {livreurId
                ? 'Espèces encaissées par le livreur depuis son espace.'
                : 'Espèces que vous avez encaissées. La boutique confirme quand elle les reçoit.'}
            </p>
          </div>

          {livreurId && cash.balance > 0 && (
            <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); settle(); }}>
              <Input label={correction ? `Montant à retirer du compte (${currency})` : `Montant reçu en espèces (${currency})`}
                type="number" min="0" step="any" inputMode="decimal" value={amount}
                onChange={(e) => setAmount(e.target.value)}
                error={tooHigh ? `Au plus ${fmt(cash.balance)}` : undefined} />
              {value > 0 && value < cash.balance && (
                <p className="text-xs text-content-secondary">Il restera {fmt(cash.balance - value)} à remettre.</p>
              )}
              {canCorrect && (
                <label className="flex items-center gap-3 min-h-[44px] text-sm text-content-secondary cursor-pointer">
                  <input type="checkbox" className="w-5 h-5" checked={correction} onChange={(e) => setCorrection(e.target.checked)} />
                  Pas d&apos;argent reçu : erreur ou dépense
                </label>
              )}
              {correction && (
                <Input label="Motif" value={reason} maxLength={160} onChange={(e) => setReason(e.target.value)}
                  placeholder="Ex : payé par Wave, essence" />
              )}
              <Button type="submit" className="w-full h-12" loading={saving} disabled={!valid}>
                {correction ? 'Corriger le compte' : 'J\'ai reçu l\'argent'}
              </Button>
            </form>
          )}

          {cash.entries.length === 0 ? (
            <EmptyState icon={Banknote} title="Aucun encaissement"
              description="Les espèces encaissées par le livreur depuis son espace apparaissent ici." />
          ) : (
            <ul className="divide-y divide-surface-border">
              {cash.entries.map((e) => (
                <li key={e.id} className="py-3 flex items-start justify-between gap-3 text-sm">
                  <span className="min-w-0">
                    <span className="block text-content-primary break-words">{livreurCashLabel(e)}</span>
                    <span className="block text-xs text-content-muted">{formatDate(e.created_at)}</span>
                    {livreurId && canCorrect && e.requalifiable && (
                      <button type="button" disabled={saving} onClick={() => requalify(e)}
                        className="min-h-[44px] text-content-brand font-medium hover:underline disabled:opacity-50">
                        C&apos;était des espèces
                      </button>
                    )}
                  </span>
                  <span className={`shrink-0 font-medium tabular-nums ${e.kind === 'declared' ? 'text-content-muted' : 'text-content-primary'}`}>
                    {e.kind === 'declared' ? '' : e.kind === 'collected' ? '+ ' : '− '}{fmt(e.amount)}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
    </SideDrawer>
  );
}
