'use client';

import { useState } from 'react';
import { Banknote, CreditCard, Loader2, Smartphone } from 'lucide-react';
import { Modal } from '@/components/ui/Modal';
import { formatCurrency } from '@/lib/utils';

export type FinalizeMode = 'bl' | 'cash' | 'acompte';
export type DepositMethod = 'cash' | 'card' | 'mobile_money';

export interface FinalizePayload {
  mode: FinalizeMode;
  customerName: string;
  customerPhone: string;
  /** cash : montant reçu · acompte : montant versé · bl : 0 */
  amount: number;
  /** Mode de l'acompte : seules les espèces entrent dans la caisse */
  method: DepositMethod;
}

interface Props {
  mode: FinalizeMode;
  total: number;
  currency: string;
  defaultName: string;
  defaultPhone: string;
  submitting: boolean;
  error: string | null;
  onCancel: () => void;
  onConfirm: (p: FinalizePayload) => void;
}

const TITLES: Record<FinalizeMode, string> = {
  bl: 'Bon de livraison',
  cash: 'Encaisser la commande',
  acompte: 'Enregistrer un acompte',
};

const DEPOSIT_METHODS = [
  { id: 'cash',         label: 'Espèces',      icon: Banknote },
  { id: 'card',         label: 'Carte',        icon: CreditCard },
  { id: 'mobile_money', label: 'Mobile Money', icon: Smartphone },
] as const;

const num = (v: string) => {
  const n = parseFloat(v.replace(',', '.'));
  return Number.isFinite(n) ? n : 0;
};

export function FinalizeDialog({
  mode, total, currency, defaultName, defaultPhone, submitting, error, onCancel, onConfirm,
}: Props) {
  const [name, setName] = useState(defaultName);
  const [phone, setPhone] = useState(defaultPhone);
  const [amountStr, setAmountStr] = useState('');
  const [method, setMethod] = useState<DepositMethod>('cash');
  const fmt = (n: number) => formatCurrency(n, currency);

  const amount = num(amountStr);
  const change = mode === 'cash' && amount > total ? amount - total : 0;
  const remaining = mode === 'acompte' ? Math.max(0, total - amount) : 0;

  const nameRequired = mode !== 'cash';
  const disabled =
    submitting ||
    (nameRequired && !name.trim()) ||
    (mode === 'cash' && amount < total - 0.01) ||
    (mode === 'acompte' && (amount <= 0 || amount >= total - 0.01));

  return (
    <Modal
      title={TITLES[mode]}
      onClose={onCancel}
      size="sm"
      guard={submitting}
      footer={
        <div className="flex gap-2">
          <button onClick={onCancel} className="btn-secondary flex-1 h-10" disabled={submitting}>
            Annuler
          </button>
          <button
            onClick={() => onConfirm({ mode, customerName: name.trim(), customerPhone: phone.trim(), method, amount })}
            disabled={disabled}
            className="btn-primary flex-1 h-10 flex items-center justify-center gap-2 disabled:opacity-40"
          >
            {submitting && <Loader2 className="w-4 h-4 animate-spin" />}
            {mode === 'bl' ? 'Créer le bon' : mode === 'cash' ? 'Confirmer' : "Confirmer l'acompte"}
          </button>
        </div>
      }
    >
      <div className="space-y-4">
        <div className="flex justify-between items-center bg-surface-input rounded-xl px-4 py-3">
          <span className="text-content-secondary text-sm">
            {mode === 'bl' ? 'Net à payer plus tard' : 'Net à payer'}
          </span>
          <span className="text-2xl font-bold text-content-brand tabular-nums">{fmt(total)}</span>
        </div>

        <div>
          <label className="label">
            Nom du client {nameRequired && <span className="text-status-error">*</span>}
          </label>
          <input className="input" value={name} onChange={(e) => setName(e.target.value)} autoFocus />
        </div>
        <div>
          <label className="label">Téléphone</label>
          <input className="input" type="tel" inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} />
        </div>

        {mode === 'cash' && (
          <div>
            <label className="label">Montant reçu</label>
            <input
              className="input text-xl font-bold text-center tabular-nums"
              inputMode="decimal"
              value={amountStr}
              onChange={(e) => setAmountStr(e.target.value)}
              placeholder={String(total)}
            />
            {change > 0 && (
              <div className="mt-2 flex justify-between text-sm text-status-success">
                <span>Monnaie à rendre</span>
                <span className="font-bold tabular-nums">{fmt(change)}</span>
              </div>
            )}
          </div>
        )}

        {mode === 'acompte' && (
          <div>
            <p className="label">Mode de paiement de l&apos;acompte</p>
            <div className="grid grid-cols-3 gap-2" role="group" aria-label="Mode de paiement de l'acompte">
              {DEPOSIT_METHODS.map(({ id, label, icon: Icon }) => (
                <button
                  key={id}
                  type="button"
                  aria-pressed={method === id}
                  onClick={() => setMethod(id)}
                  className={`flex flex-col items-center justify-center gap-1 min-h-[56px] rounded-xl border text-xs font-medium transition-colors ${
                    method === id
                      ? 'border-brand-500 bg-badge-brand text-content-brand'
                      : 'border-surface-border text-content-secondary hover:text-content-primary'
                  }`}
                >
                  <Icon className="w-5 h-5" aria-hidden />
                  {label}
                </button>
              ))}
            </div>
          </div>
        )}

        {mode === 'acompte' && (
          <div>
            <label className="label">Montant versé</label>
            <input
              className="input text-xl font-bold text-center tabular-nums"
              inputMode="decimal"
              value={amountStr}
              onChange={(e) => setAmountStr(e.target.value)}
              placeholder="0"
            />
            {amount > 0 && (
              <div className="mt-2 flex justify-between text-sm text-status-warning">
                <span>Reste à régler</span>
                <span className="font-bold tabular-nums">{fmt(remaining)}</span>
              </div>
            )}
          </div>
        )}

        {error && (
          <p className="text-sm text-status-error bg-badge-error border border-status-error rounded-xl px-3 py-2">
            {error}
          </p>
        )}
      </div>
    </Modal>
  );
}
