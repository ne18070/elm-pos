'use client';

import { useCallback, useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { AlertTriangle, ChevronRight } from 'lucide-react';
import { Button, Select, Textarea } from '@/components/ui';
import { Modal } from '@/components/ui/Modal';
import { useNotificationStore } from '@/store/notifications';
import { closeProblemAlert } from '@/lib/alert-cleanup';
import { toUserError } from '@/lib/user-error';
import { formatDate } from '@/lib/utils';
import { PROBLEM_ANSWERS, PROBLEM_REASONS, type ProblemAnswer } from '@domain/order-problem';
import {
  getOrderProblem, getShopProblems, replyOrderProblem, type ShopProblem,
} from '@services/supabase/order-problems';

/** Réponse envoyée : la liste en tête de « Commandes » se met à jour */
const PROBLEMS_EVENT = 'elm-pos:order-problems:changed';

/** En tête de « Commandes » : clients qui attendent une réponse de la boutique (migration 251) */
export function OrderProblemsBanner({ businessId, onOpen }: { businessId: string; onOpen: (orderId: string) => void }) {
  const [problems, setProblems] = useState<ShopProblem[]>([]);

  useEffect(() => {
    let stale = false;
    const load = () => getShopProblems(businessId)
      .then((all) => { if (!stale) setProblems(all.filter((p) => p.status === 'open')); })
      // Hors ligne : la dernière liste connue reste affichée
      .catch(() => {});
    setProblems([]);
    load();
    window.addEventListener('focus', load);
    window.addEventListener(PROBLEMS_EVENT, load);
    return () => {
      stale = true;
      window.removeEventListener('focus', load);
      window.removeEventListener(PROBLEMS_EVENT, load);
    };
  }, [businessId]);

  if (problems.length === 0) return null;
  return (
    <div className="rounded-xl bg-badge-error text-status-error overflow-hidden">
      <p className="px-3 pt-2 text-sm font-semibold flex items-center gap-2">
        <AlertTriangle className="w-4 h-4 shrink-0" />
        {problems.length === 1 ? 'Un client attend votre réponse' : `${problems.length} clients attendent votre réponse`}
      </p>
      <ul className="max-h-36 overflow-y-auto">
        {problems.map((p) => (
          <li key={p.order_id}>
            <button
              onClick={() => onOpen(p.order_id)}
              className="w-full min-h-11 px-3 flex items-center gap-2 text-left text-sm hover:underline"
            >
              <span className="flex-1 min-w-0 truncate">
                <span className="font-medium">{p.customer_name || 'Client'}</span> · {PROBLEM_REASONS[p.reason]}
                {p.with_elm && ' · suivi par ELM'}
              </span>
              <ChevronRight className="w-4 h-4 shrink-0" />
            </button>
          </li>
        ))}
      </ul>
    </div>
  );
}

/** Problème de la commande ouverte : ce que dit le client, la réponse, la décision d'ELM */
export function OrderProblemPanel({ businessId, orderId }: { businessId: string; orderId: string }) {
  const [problem, setProblem] = useState<ShopProblem | null>(null);
  const [replying, setReplying] = useState(false);

  const load = useCallback(() => getOrderProblem(businessId, orderId), [businessId, orderId]);

  useEffect(() => {
    let stale = false;
    setProblem(null);
    setReplying(false);
    load().then((p) => { if (!stale) setProblem(p); }).catch(() => {});
    return () => { stale = true; };
  }, [load]);

  // Réponse d'une commande ouverte juste avant : jamais affichée sur la nouvelle
  if (!problem || problem.order_id !== orderId) return null;
  const p = problem;
  const open = p.status === 'open';
  const title = open ? 'Le client signale un problème'
    : p.status === 'answered' ? 'Vous avez répondu au client'
    : p.status === 'solved' ? 'Problème réglé' : 'Problème clos par ELM';
  const hint = open
    ? p.with_elm
      ? "L'équipe ELM suit ce problème. Répondez au client dès maintenant."
      : `Répondez avant le ${formatDate(p.reply_by)}. Ensuite, l'équipe ELM prend le relais.`
    : p.status === 'answered' ? "Il doit confirmer que c'est réglé."
    : p.status === 'solved' ? "Le client l'a confirmé." : p.elm_message;

  return (
    <div className={`rounded-xl p-3 space-y-1.5 text-sm ${open ? 'bg-badge-error text-status-error' : 'bg-surface-input text-content-secondary'}`}>
      <p className="font-semibold">{title}</p>
      <p>{PROBLEM_REASONS[p.reason]}</p>
      {p.details && <p className="break-words">« {p.details} »</p>}
      {p.shop_answer && p.status !== 'solved' && (
        <p className="break-words">
          Votre réponse : {[PROBLEM_ANSWERS[p.shop_answer], p.shop_message].filter(Boolean).join('. ')}
        </p>
      )}
      {open && p.shop_answer && (
        <p className="break-words">
          Le client répond que ce n&apos;est pas réglé{p.client_reply ? ` : « ${p.client_reply} »` : '.'}
        </p>
      )}
      {hint && <p className="break-words">{hint}</p>}
      {open && <Button className="w-full h-11" onClick={() => setReplying(true)}>Répondre au client</Button>}
      {replying && (
        <ReplyModal
          orderId={orderId}
          onClose={() => setReplying(false)}
          onDone={async () => {
            setReplying(false);
            window.dispatchEvent(new Event(PROBLEMS_EVENT));
            void closeProblemAlert(orderId);
            await load().then(setProblem).catch(() => {});
          }}
        />
      )}
    </div>
  );
}

function ReplyModal({ orderId, onClose, onDone }: { orderId: string; onClose: () => void; onDone: () => Promise<void> }) {
  const { success } = useNotificationStore();
  const [answer, setAnswer] = useState<ProblemAnswer | ''>('');
  const [message, setMessage] = useState('');
  const [sending, setSending] = useState(false);
  const [error, setError] = useState('');
  const needsMessage = answer === 'resolved';

  async function send() {
    if (!answer) return;
    if (needsMessage && message.trim().length < 3) {
      setError('Expliquez au client comment le problème a été réglé.');
      return;
    }
    setSending(true);
    setError('');
    try {
      await replyOrderProblem(orderId, answer, message);
      success('Réponse envoyée au client');
      await onDone();
    } catch (err) {
      setError(toUserError(err));
      setSending(false);
    }
  }

  return createPortal(
    <Modal size="sm" title="Répondre au client" onClose={onClose}>
      <div className="space-y-4">
        <p className="text-sm text-content-secondary">
          Il confirmera que c&apos;est réglé. Sinon, l&apos;équipe ELM prend le relais.
        </p>
        <Select
          label="Votre réponse" value={answer} disabled={sending}
          onChange={(e) => { setAnswer(e.target.value as ProblemAnswer | ''); setError(''); }}
          // Répondre n'agit pas sur la commande : le rappeler évite un oubli
          hint={answer === 'redeliver' ? 'Pensez à relancer la livraison ou à prévenir votre livreur.'
            : answer === 'refunded' ? "Rendez d'abord l'argent, et enregistrez-le dans la commande." : undefined}
        >
          <option value="">Choisissez…</option>
          {(Object.keys(PROBLEM_ANSWERS) as ProblemAnswer[]).map((a) => (
            <option key={a} value={a}>{PROBLEM_ANSWERS[a]}</option>
          ))}
        </Select>
        <Textarea
          label={needsMessage ? "Comment l'avez-vous réglé ?" : 'Message au client (facultatif)'}
          value={message} maxLength={500} rows={3} disabled={sending}
          placeholder="Ex : le livreur repasse demain à 10 h"
          onChange={(e) => { setMessage(e.target.value); setError(''); }}
          error={error || undefined}
        />
        <Button className="w-full h-12" loading={sending} disabled={!answer} onClick={send}>Envoyer la réponse</Button>
      </div>
    </Modal>,
    document.body,
  );
}
