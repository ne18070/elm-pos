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
  getLivreurCash, payLivreur, requalifyLivreurPayment, settleLivreurCash,
  type LivreurCash, type LivreurCashEntry, type LivreurPayMethod,
} from '@services/supabase/livreur-cash';

/** Mêmes textes que l'appli (LivreurCashEntry.label, buyer_app/lib/partner/livreur_cash.dart) */
function livreurCashLabel(e: LivreurCashEntry): string {
  switch (e.kind) {
    case 'collected': return ['Encaissé', e.order_label, e.note].filter(Boolean).join(' · ');
    case 'declared':  return [`Déclaré : ${e.note?.toLowerCase() ?? 'autre paiement'}`, e.order_label].filter(Boolean).join(' · ');
    case 'remitted':  return ['Remis à la boutique', e.actor_name && `reçu par ${e.actor_name}`].filter(Boolean).join(' · ');
    case 'fee':       return ['Frais de livraison gardés', e.order_label].filter(Boolean).join(' · ');
    case 'paid':      return [`Payé au livreur en ${e.method === 'mobile_money' ? 'mobile money' : 'espèces'}`, e.actor_name && `par ${e.actor_name}`].filter(Boolean).join(' · ');
    default:          return ['Corrigé', e.note].filter(Boolean).join(' · ');
  }
}

/** Effet sur ce que le livreur doit */
const SIGN: Record<LivreurCashEntry['kind'], string> = {
  collected: '+ ', paid: '+ ', declared: '', remitted: '− ', corrected: '− ', fee: '− ',
};

const PAY_METHODS: { value: LivreurPayMethod; label: string }[] = [
  { value: 'cash',         label: 'Espèces de la caisse' },
  { value: 'mobile_money', label: 'Mobile money' },
];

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

/** Compte d'un livreur (migration 219) : espèces encaissées, remises, reste à remettre. Solde négatif
 *  (frais de livraison qui lui reviennent, migration 229) : la boutique lui doit de l'argent. */
export function LivreurCashDrawer({ businessId, currency, livreurId, canCorrect = false, onClose, onChanged }: Props) {
  const { success, error: notifError } = useNotificationStore();
  const [cash, setCash] = useState<LivreurCash | null>(null);
  const [loadError, setLoadError] = useState('');
  const [amount, setAmount] = useState('');
  const [correction, setCorrection] = useState(false);
  const [reason, setReason] = useState('');
  const [method, setMethod] = useState<LivreurPayMethod>('cash');
  const [saving, setSaving] = useState(false);

  const load = useCallback(async () => {
    try {
      const fresh = await getLivreurCash(businessId, livreurId);
      setCash(fresh);
      setAmount(fresh && fresh.balance !== 0 ? String(Math.abs(fresh.balance)) : '');
      setLoadError(fresh ? '' : 'Compte livreur introuvable.');
    } catch (err) {
      setLoadError(toUserError(err));
    }
  }, [businessId, livreurId]);
  useEffect(() => { load(); }, [load]);

  const fmt     = (n: number) => formatCurrency(n, currency);
  const value   = amount.trim() ? Number(amount) : NaN;
  // La boutique doit au livreur : on le paie ; sinon on reçoit son argent
  const toPay   = !!cash && cash.balance < 0;
  const due     = Math.abs(cash?.balance ?? 0);
  const tooHigh = !!cash && value > due;
  const valid   = value > 0 && !tooHigh && (toPay || !correction || !!reason.trim());
  const feesKept = !!cash?.entries.some((e) => e.kind === 'fee');

  async function settle() {
    if (!cash || !valid || saving) return;
    setSaving(true);
    try {
      if (toPay) await payLivreur(cash, value, method);
      else await settleLivreurCash(cash, value, correction ? reason.trim() : undefined);
      success(toPay ? 'Paiement au livreur enregistré' : correction ? 'Correction enregistrée' : 'Argent reçu enregistré');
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
      title={livreurId ? (cash?.name ?? 'Livreur') : toPay ? 'Argent à recevoir' : 'Argent à remettre'}>
      {!cash ? (
        loadError
          ? <div className="space-y-3"><p className="text-sm text-status-error">{loadError}</p><Button onClick={load}>Réessayer</Button></div>
          : <SkeletonRows />
      ) : (
        <div className="space-y-5">
          <div>
            <p className="text-sm text-content-secondary">
              {toPay ? (livreurId ? 'À payer au livreur' : 'La boutique vous doit') : (livreurId ? 'À recevoir' : 'À remettre à la boutique')}
            </p>
            <p className="text-3xl font-bold text-content-primary">{fmt(due)}</p>
            <p className="text-xs text-content-muted">
              {toPay
                ? (livreurId
                  ? 'Frais de livraison qui lui reviennent. Déduits de ses prochaines espèces, ou payez-le maintenant.'
                  : 'Vos frais de livraison. Déduits des prochaines espèces que vous encaissez, ou payés par la boutique.')
                : (livreurId
                  ? `Espèces encaissées par le livreur depuis son espace${feesKept ? ', ses frais de livraison déjà déduits' : ''}.`
                  : `Espèces que vous avez encaissées${feesKept ? ', vos frais de livraison déjà déduits' : ''}. La boutique confirme quand elle les reçoit.`)}
            </p>
          </div>

          {livreurId && cash.balance !== 0 && (
            <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); settle(); }}>
              <Input label={toPay ? `Montant payé au livreur (${currency})` : correction ? `Montant à retirer du compte (${currency})` : `Montant reçu en espèces (${currency})`}
                type="number" min="0" step="any" inputMode="decimal" value={amount}
                onChange={(e) => setAmount(e.target.value)}
                error={tooHigh ? `Au plus ${fmt(due)}` : undefined} />
              {value > 0 && value < due && (
                <p className="text-xs text-content-secondary">Il restera {fmt(due - value)} à {toPay ? 'payer' : 'remettre'}.</p>
              )}
              {toPay && (
                <fieldset>
                  <legend className="label">Payé en</legend>
                  <div className="grid grid-cols-2 gap-2">
                    {PAY_METHODS.map((m) => (
                      <label key={m.value} className={`min-h-[44px] px-3 flex items-center gap-2 rounded-xl border text-sm cursor-pointer ${
                        method === m.value ? 'border-brand-500 text-content-primary font-medium' : 'border-surface-border text-content-secondary'
                      }`}>
                        <input type="radio" name="livreur-pay-method" checked={method === m.value} onChange={() => setMethod(m.value)} />
                        {m.label}
                      </label>
                    ))}
                  </div>
                </fieldset>
              )}
              {!toPay && canCorrect && (
                <label className="flex items-center gap-3 min-h-[44px] text-sm text-content-secondary cursor-pointer">
                  <input type="checkbox" className="w-5 h-5" checked={correction} onChange={(e) => setCorrection(e.target.checked)} />
                  Pas d&apos;argent reçu : erreur ou dépense
                </label>
              )}
              {!toPay && correction && (
                <Input label="Motif" value={reason} maxLength={160} onChange={(e) => setReason(e.target.value)}
                  placeholder="Ex : payé par Wave, essence" />
              )}
              <Button type="submit" className="w-full h-12" loading={saving} disabled={!valid}>
                {toPay ? 'J\'ai payé le livreur' : correction ? 'Corriger le compte' : 'J\'ai reçu l\'argent'}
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
                    {SIGN[e.kind]}{fmt(e.amount)}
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
