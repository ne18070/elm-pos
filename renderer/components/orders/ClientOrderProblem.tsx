'use client';

import { useEffect, useRef, useState } from 'react';
import { AlertTriangle, CheckCircle2, Circle, CircleDot } from 'lucide-react';
import { Button, Textarea } from '@/components/ui';
import {
  ClientProblemError, confirmClientProblem, reportClientProblem, type ClientProblemState,
} from '@services/supabase/order-problems';
import {
  PROBLEM_ANSWERS_CLIENT, PROBLEM_REASONS, PROBLEM_REASONS_CLIENT, type ProblemReason,
} from '@domain/order-problem';

const OFFLINE = 'Envoi impossible. Vérifiez votre connexion et réessayez.';

type Problem = NonNullable<ClientProblemState['problem']>;

/** Mêmes textes que l'appli (orderProblemClientText, order_problem_widgets.dart) */
function problemText(p: Problem, shop: string): { title: string; text: string } {
  switch (p.status) {
    case 'open':
      if (p.with_elm) {
        return {
          title: "L'équipe ELM suit votre problème",
          text: `${shop} doit aussi vous répondre. Gardez votre téléphone joignable : nous pouvons vous appeler.`,
        };
      }
      return {
        title: 'Problème envoyé à la boutique',
        text: `${shop} a jusqu'au ${new Date(p.reply_by).toLocaleString('fr-FR', {
          day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit',
        })} pour répondre. Sans réponse, l'équipe ELM prend le relais.`,
      };
    case 'answered':
      return { title: p.shop_answer ? PROBLEM_ANSWERS_CLIENT[p.shop_answer] : 'La boutique a répondu', text: '' };
    case 'solved':
      return { title: 'Problème réglé', text: '' };
    default:
      return { title: "Réponse de l'équipe ELM", text: p.elm_message ?? '' };
  }
}

/**
 * « J'ai un problème avec cette commande » (migration 251) pour le client du site, ou
 * l'état du problème déjà signalé. Rien si le serveur n'autorise aucun motif.
 */
export function ClientOrderProblem({ token, shopName, state, onChange }: {
  token: string;
  shopName: string;
  state: ClientProblemState;
  onChange: (state: ClientProblemState) => void;
}) {
  const [form, setForm] = useState<'report' | 'dispute' | null>(null);
  const [reason, setReason] = useState<ProblemReason | null>(null);
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const formRef = useRef<HTMLDivElement>(null);

  // La page est longue : le formulaire ouvert en bas doit être vu
  useEffect(() => {
    if (form) formRef.current?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }, [form]);

  const { problem, reasons } = state;
  if (!problem && reasons.length === 0) return null;

  // Motif encore permis après un rafraîchissement ; un seul possible : déjà choisi
  const chosen = reasons.length === 1 ? reasons[0] : reason && reasons.includes(reason) ? reason : null;

  function open(next: 'report' | 'dispute' | null) {
    setForm(next);
    setText('');
    setReason(null);
    setError(null);
  }

  async function run(action: () => Promise<ClientProblemState>) {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      onChange(await action());
      open(null);
    } catch (e) {
      setError(e instanceof ClientProblemError ? e.message : OFFLINE);
    } finally {
      setBusy(false);
    }
  }

  const shown = problem ? problemText(problem, shopName) : null;
  const errorLine = error && <p role="alert" className="text-sm text-status-error">{error}</p>;

  return (
    <section className="bg-surface-card rounded-2xl shadow-sm border border-surface-border p-5 space-y-3">
      {problem && shown && (
        <div className="space-y-2" aria-live="polite">
          <h3 className="flex items-center gap-2 font-semibold text-content-primary">
            {problem.status === 'solved'
              ? <CheckCircle2 className="w-5 h-5 shrink-0 text-status-success" />
              : <AlertTriangle className="w-5 h-5 shrink-0 text-status-warning" />}
            {shown.title}
          </h3>
          <p className="text-xs text-content-muted">Problème signalé : {PROBLEM_REASONS[problem.reason]}</p>
          {shown.text && <p className="text-sm text-content-secondary">{shown.text}</p>}
          {problem.status === 'answered' && problem.shop_message && (
            <p className="text-sm text-content-secondary italic">« {problem.shop_message} »</p>
          )}
        </div>
      )}

      {problem?.status === 'answered' && form !== 'dispute' && (
        <div className="flex flex-col gap-2">
          <Button size="lg" loading={busy} onClick={() => run(() => confirmClientProblem(token, true))}>
            C&apos;est réglé
          </Button>
          {problem.can_dispute && (
            <Button variant="secondary" size="lg" disabled={busy} onClick={() => open('dispute')}>
              Toujours pas réglé
            </Button>
          )}
        </div>
      )}
      {problem?.status === 'open' && (
        <Button variant="secondary" size="lg" loading={busy} onClick={() => run(() => confirmClientProblem(token, true))}>
          C&apos;est réglé entre-temps
        </Button>
      )}

      {form === 'dispute' && problem?.status === 'answered' && (
        <div ref={formRef} className="space-y-3">
          <p className="text-sm text-content-secondary">L&apos;équipe ELM va suivre votre problème avec la boutique.</p>
          <Textarea label="Qu'est-ce qui ne va pas ? (facultatif)" maxLength={500} disabled={busy}
            value={text} onChange={(e) => setText(e.target.value)} />
          <div className="flex flex-col gap-2">
            <Button size="lg" loading={busy} onClick={() => run(() => confirmClientProblem(token, false, text))}>
              Prévenir ELM
            </Button>
            <Button variant="ghost" size="lg" disabled={busy} onClick={() => open(null)}>Annuler</Button>
          </div>
        </div>
      )}

      {reasons.length > 0 && form !== 'report' && (
        <Button variant="secondary" size="lg" className="w-full" icon={<AlertTriangle className="w-4 h-4" />}
          onClick={() => open('report')}>
          J&apos;ai un problème avec cette commande
        </Button>
      )}
      {reasons.length > 0 && form === 'report' && (
        <div ref={formRef} className="space-y-3">
          <h3 className="font-semibold text-content-primary">Quel est le problème ?</h3>
          <p className="text-sm text-content-secondary">
            {chosen === 'not_received'
              ? `${shopName} et l'équipe ELM sont prévenues tout de suite.`
              : `${shopName} doit vous répondre sous 24 h. Sinon, l'équipe ELM prend le relais.`}
          </p>
          <div role="radiogroup" aria-label="Quel est le problème ?" className="space-y-2">
            {reasons.map((r) => (
              <button key={r} type="button" role="radio" aria-checked={chosen === r} disabled={busy}
                onClick={() => setReason(r)}
                className={`w-full min-h-[44px] flex items-center gap-3 rounded-xl border px-3 py-2 text-left text-sm text-content-primary ${
                  chosen === r ? 'border-brand-500 bg-badge-brand' : 'border-surface-border'}`}>
                {chosen === r
                  ? <CircleDot className="w-5 h-5 shrink-0 text-content-brand" />
                  : <Circle className="w-5 h-5 shrink-0 text-content-muted" />}
                {PROBLEM_REASONS_CLIENT[r]}
              </button>
            ))}
          </div>
          <Textarea label="Précisions (facultatif)" maxLength={500} disabled={busy}
            placeholder="Ex : l'écran est cassé, il manque un article…"
            value={text} onChange={(e) => setText(e.target.value)} />
          <div className="flex flex-col gap-2">
            <Button size="lg" loading={busy} disabled={!chosen}
              onClick={() => chosen && run(() => reportClientProblem(token, chosen, text))}>
              Envoyer
            </Button>
            <Button variant="ghost" size="lg" disabled={busy} onClick={() => open(null)}>Annuler</Button>
          </div>
          <p className="text-center text-xs text-content-muted">
            La boutique et ELM lisent ce message. Il n&apos;est pas public.
          </p>
        </div>
      )}
      {errorLine}
    </section>
  );
}
