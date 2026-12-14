'use client';

import { useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { Button, Input } from '@/components/ui';
import { Modal } from '@/components/ui/Modal';
import { toUserError } from '@/lib/user-error';
import { confirmOrderHandover } from '@services/supabase/orders';

/** Mêmes motifs que l'appli (buyer_app/lib/partner/delivery_code_sheet.dart) */
const NO_CODE_REASONS = [
  'Le client ne trouve pas son code',
  'Remise à un proche ou au gardien',
  'Téléphone du client éteint',
];

interface Request {
  orderId: string;
  userId: string;
  attemptsLeft: number;
  resolve: (delivered: boolean) => void;
}

/**
 * « Livrée » : demande le code du client si la commande en a un (migration 213).
 * `deliver` renvoie false si la personne referme sans livrer, et lève les refus du
 * serveur ; `codeDialog` est à poser dans la page.
 */
export function useDeliveryCode() {
  const [request, setRequest] = useState<Request | null>(null);

  async function deliver(orderId: string, userId: string): Promise<boolean> {
    const first = await confirmOrderHandover(orderId, userId);
    if (first.ok) return true;
    return new Promise((resolve) => {
      setRequest({ orderId, userId, attemptsLeft: first.attempts_left ?? 0, resolve });
    });
  }

  const codeDialog = request && createPortal(
    <DeliveryCodeModal
      request={request}
      onDone={(delivered) => { request.resolve(delivered); setRequest(null); }}
    />,
    document.body,
  );
  return { deliver, codeDialog };
}

function DeliveryCodeModal({ request, onDone }: { request: Request; onDone: (delivered: boolean) => void }) {
  const [code, setCode] = useState('');
  const [left, setLeft] = useState(request.attemptsLeft);
  const [withoutCode, setWithoutCode] = useState(request.attemptsLeft <= 0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  // Fermée pendant l'envoi : la réponse ne doit pas être perdue
  const sending = useRef(false);

  async function send(proof: { code?: string; noCodeReason?: string }) {
    if (sending.current) return;
    sending.current = true;
    setBusy(true);
    setError('');
    try {
      const result = await confirmOrderHandover(request.orderId, request.userId, proof);
      if (result.ok) { onDone(true); return; }
      const remaining = result.attempts_left ?? 0;
      setLeft(remaining);
      setCode('');
      if (remaining > 0) setError(`Code incorrect. Encore ${remaining} essai${remaining > 1 ? 's' : ''}.`);
      else setWithoutCode(true);
    } catch (err) {
      setError(toUserError(err));
    } finally {
      sending.current = false;
      setBusy(false);
    }
  }

  return (
    <Modal
      size="sm"
      title={withoutCode ? 'Livrer sans le code' : 'Code du client'}
      onClose={() => { if (!sending.current) onDone(false); }}
    >
      {withoutCode ? (
        <div className="space-y-3">
          <p className="text-sm text-content-secondary">
            {left <= 0 && 'Trop de codes incorrects. '}
            Pourquoi ? Le motif est enregistré et le client est prévenu.
          </p>
          {error && <p className="text-sm text-status-error" role="alert">{error}</p>}
          {NO_CODE_REASONS.map((reason) => (
            <Button key={reason} variant="secondary" className="w-full min-h-[44px]" disabled={busy}
              onClick={() => send({ noCodeReason: reason })}>
              {reason}
            </Button>
          ))}
          {left > 0 && (
            <Button variant="ghost" className="w-full min-h-[44px]" disabled={busy}
              onClick={() => { setWithoutCode(false); setError(''); }}>
              Saisir le code
            </Button>
          )}
        </div>
      ) : (
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); if (code.length === 4) send({ code }); }}>
          <p className="text-sm text-content-secondary">
            Demandez-lui les 4 chiffres affichés dans sa commande.
          </p>
          <Input
            label="Code à 4 chiffres" autoFocus inputMode="numeric" autoComplete="off" maxLength={4}
            value={code} error={error}
            onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
            className="text-center text-2xl font-bold tracking-[0.5em]"
          />
          <Button type="submit" className="w-full h-12" loading={busy} disabled={code.length !== 4}>
            Valider la livraison
          </Button>
          <Button type="button" variant="ghost" className="w-full min-h-[44px]" disabled={busy}
            onClick={() => { setWithoutCode(true); setError(''); }}>
            Le client n&apos;a pas son code
          </Button>
        </form>
      )}
    </Modal>
  );
}
