'use client';

import { useEffect, useState } from 'react';
import { MessageCircle } from 'lucide-react';
import { Button, Input } from '@/components/ui';
import { toUserError } from '@/lib/user-error';
import { formatCurrency } from '@/lib/utils';
import { canSetDeliveryFee, isDeliveryFeeToSet } from '@/lib/order-delivery';
import { deliveryFeeMessage } from '@/lib/delivery-share';
import { triggerWhatsAppShare } from '@/lib/whatsapp-direct';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { setOrderDeliveryFee } from '@services/supabase/orders';
import type { Order } from '@pos-types';

interface Props {
  order: Order;
  currency: string;
  /** Commande en cours de modification : montant affiché seulement */
  readOnly: boolean;
  onChanged: (patch: Partial<Order>) => void;
}

/**
 * Ligne « Frais de livraison » des totaux. « À voir avec la boutique » : la boutique
 * les fixe ici avant d'encaisser (migration 217) ; annoncés au client en commandant,
 * ils peuvent seulement baisser.
 */
export function OrderDeliveryFee({ order, currency, readOnly, onChanged }: Props) {
  const { business } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const [amount, setAmount] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  // Client sans l'appli : à prévenir par WhatsApp
  const [toTell, setToTell] = useState(false);
  useEffect(() => { setAmount(null); setToTell(false); }, [order.id]);

  const current  = Number(order.delivery_fee ?? 0);
  const toSet    = isDeliveryFeeToSet(order);
  const editable = !readOnly && canSetDeliveryFee(order);
  const fmt      = (n: number) => formatCurrency(n, currency);
  if (!toSet && current <= 0 && !editable) return null;

  const fee     = amount?.trim() ? Number(amount) : NaN;
  const tooHigh = !order.delivery_fee_open && fee > current;
  const valid   = fee >= 0 && !tooHigh;

  async function save() {
    if (!valid || saving) return;
    setSaving(true);
    try {
      const result = await setOrderDeliveryFee(order.id, fee);
      onChanged({
        delivery_fee: result.delivery_fee, total: result.total, delivery_fee_set_at: new Date().toISOString(),
      });
      setAmount(null);
      setToTell(!result.client_notified && !!order.customer_phone);
      success(result.client_notified ? 'Frais enregistrés : le client est prévenu' : 'Frais de livraison enregistrés');
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between gap-3 text-sm text-content-secondary">
        <span>Frais de livraison</span>
        <span className="flex items-center gap-2">
          {toSet
            ? <span className="font-medium text-status-warning">À fixer</span>
            : <span>{current > 0 ? fmt(current) : 'Offerts'}</span>}
          {editable && amount === null && (
            <Button type="button" variant={toSet ? 'primary' : 'ghost'} size="sm" className="min-h-[44px]"
              onClick={() => setAmount(toSet ? '' : String(current))}>
              {toSet ? 'Fixer' : 'Modifier'}
            </Button>
          )}
        </span>
      </div>

      {toSet && amount === null && editable && (
        <p className="text-xs text-status-warning">
          Le client a commandé sans connaître les frais : fixez-les avant d&apos;encaisser.
        </p>
      )}

      {editable && amount !== null && (
        <form className="space-y-2" onSubmit={(e) => { e.preventDefault(); save(); }}>
          <Input
            label={`Montant (${currency})`} type="number" min="0" step="any" inputMode="decimal" autoFocus
            value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="Ex : 1500"
            error={tooHigh ? `Au plus ${fmt(current)}, annoncés au client en commandant.` : undefined}
          />
          <p className="text-xs text-content-muted">
            {valid
              ? `Nouveau total : ${fmt(Number(order.total) - current + fee)}`
              : order.delivery_fee_open ? '0 = livraison offerte' : 'Vous pouvez seulement les baisser.'}
          </p>
          <div className="flex gap-2">
            <Button type="submit" className="flex-1 h-11" loading={saving} disabled={!valid}>Enregistrer</Button>
            <Button type="button" variant="ghost" className="h-11" disabled={saving} onClick={() => setAmount(null)}>Annuler</Button>
          </div>
        </form>
      )}

      {toTell && amount === null && order.customer_phone && (
        <Button type="button" variant="secondary" className="w-full h-11"
          onClick={() => triggerWhatsAppShare(order.customer_phone!, deliveryFeeMessage(order, business?.name ?? '', currency))}>
          <MessageCircle className="w-4 h-4" />
          Prévenir le client par WhatsApp
        </Button>
      )}
    </div>
  );
}
