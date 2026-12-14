'use client';

import { useState } from 'react';
import { createPortal } from 'react-dom';
import { Button, Input } from '@/components/ui';
import { Modal } from '@/components/ui/Modal';
import { DELIVERY_FAILED_REASONS, type DeliveryFailedReason } from '@/lib/order-delivery';

export interface DeliveryFailure { reason: DeliveryFailedReason; note: string }

/**
 * « Non livrée » : demande le motif (migration 218). `askFailure` renvoie null si la
 * personne referme ; `failureDialog` est à poser dans la page.
 */
export function useDeliveryFailure() {
  const [resolve, setResolve] = useState<((f: DeliveryFailure | null) => void) | null>(null);

  const askFailure = () => new Promise<DeliveryFailure | null>((r) => { setResolve(() => r); });
  const failureDialog = resolve && createPortal(
    <DeliveryFailureModal onDone={(f) => { resolve(f); setResolve(null); }} />,
    document.body,
  );
  return { askFailure, failureDialog };
}

function DeliveryFailureModal({ onDone }: { onDone: (failure: DeliveryFailure | null) => void }) {
  const [reason, setReason] = useState<DeliveryFailedReason | null>(null);
  const [note, setNote] = useState('');
  return (
    <Modal size="sm" title="Commande non livrée" onClose={() => onDone(null)}>
      <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); if (reason) onDone({ reason, note: note.trim() }); }}>
        <fieldset className="space-y-1">
          <legend className="text-sm text-content-secondary pb-2">
            Que s&apos;est-il passé ? La boutique et le client sont prévenus du motif.
          </legend>
          {(Object.entries(DELIVERY_FAILED_REASONS) as [DeliveryFailedReason, string][]).map(([key, label]) => (
            <label key={key} className="flex items-center gap-3 min-h-[44px] text-sm text-content-primary cursor-pointer">
              <input type="radio" name="delivery-failed-reason" value={key} checked={reason === key}
                onChange={() => setReason(key)} className="w-5 h-5" />
              {label}
            </label>
          ))}
        </fieldset>
        <Input label="Précision pour la boutique (facultatif)" value={note} maxLength={160}
          onChange={(e) => setNote(e.target.value)} placeholder="Ex : repasser demain après 17 h" />
        <Button type="submit" className="w-full h-12" disabled={!reason}>Signaler</Button>
      </form>
    </Modal>
  );
}
