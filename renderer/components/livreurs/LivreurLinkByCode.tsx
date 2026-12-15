'use client';

import { useEffect, useState } from 'react';
import { Clock, UserPlus, X } from 'lucide-react';
import { Button, Input } from '@/components/ui';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import {
  cancelLivreurLinkRequest, getLivreurLinkRequests, requestLivreurLink, type LivreurLinkRequest,
} from '@services/supabase/livreurs';

/**
 * Ajouter un livreur qui a déjà un compte ELM (il livre pour une autre boutique) par son
 * code « LV-… » (migration 231). Il reçoit la demande et l'accepte dans « Mes livraisons » :
 * rien n'est rattaché sans son accord. Responsables (owner / admin / manager) seulement.
 */
export function LivreurLinkByCode({ businessId }: { businessId: string }) {
  const { success, error: notifError } = useNotificationStore();
  const [code, setCode] = useState('');
  const [sending, setSending] = useState(false);
  const [pending, setPending] = useState<LivreurLinkRequest[]>([]);
  const [cancelling, setCancelling] = useState<string | null>(null);

  useEffect(() => {
    getLivreurLinkRequests(businessId).then(setPending).catch(() => {});
  }, [businessId]);

  const digits = code.toUpperCase().replace(/[^A-Z0-9]/g, '').replace(/^LV(?=.{6}$)/, '');
  const complete = digits.length === 6;

  async function send() {
    if (!complete) return;
    setSending(true);
    try {
      const req = await requestLivreurLink(businessId, code);
      success(`Demande envoyée à ${req.livreur_name} : il doit l'accepter dans son espace livreur`);
      setCode('');
      setPending(await getLivreurLinkRequests(businessId));
    } catch (e) {
      notifError(toUserError(e));
    } finally {
      setSending(false);
    }
  }

  async function cancel(id: string) {
    setCancelling(id);
    try {
      await cancelLivreurLinkRequest(id);
      setPending((list) => list.filter((r) => r.id !== id));
    } catch (e) {
      notifError(toUserError(e));
    } finally {
      setCancelling(null);
    }
  }

  return (
    <div className="card p-4 mb-4 max-w-3xl space-y-3">
      <div>
        <p className="text-sm font-semibold text-content-primary">Votre livreur a déjà un compte ELM ?</p>
        <p className="text-xs text-content-secondary">
          Demandez-lui son code livreur (dans « Mes livraisons »). Il recevra votre demande et
          l&apos;acceptera depuis son téléphone.
        </p>
      </div>
      <form
        className="flex flex-col sm:flex-row gap-2 sm:items-end"
        onSubmit={(e) => { e.preventDefault(); send(); }}
      >
        <Input
          label="Code livreur"
          placeholder="LV-7K3Q9P"
          value={code}
          onChange={(e) => setCode(e.target.value)}
          autoCapitalize="characters"
          autoComplete="off"
          maxLength={12}
          containerClassName="sm:w-56"
          className="font-mono uppercase"
        />
        <Button type="submit" size="lg" loading={sending} disabled={!complete} icon={<UserPlus className="w-4 h-4" />}>
          Envoyer la demande
        </Button>
      </form>
      {pending.length > 0 && (
        <ul className="space-y-1">
          {pending.map((r) => (
            <li key={r.id} className="flex items-center gap-2 text-sm text-content-secondary">
              <Clock className="w-4 h-4 shrink-0 text-status-warning" />
              <span className="flex-1">{r.livreur_name} — en attente de son accord</span>
              <Button variant="ghost" size="sm" loading={cancelling === r.id} onClick={() => cancel(r.id)}
                icon={<X className="w-4 h-4" />} aria-label={`Annuler la demande à ${r.livreur_name}`}>
                Annuler
              </Button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
