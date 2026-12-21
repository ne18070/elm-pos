'use client';

import { useState } from 'react';
import { MessageSquareWarning } from 'lucide-react';
import { Badge, Button, EmptyState, SkeletonCard, Tabs, Textarea } from '@/components/ui';
import { Modal } from '@/components/ui/Modal';
import { useAdminLoad } from '@/hooks/useAdminLoad';
import { useUrlTab } from '@/hooks/useUrlTab';
import { refreshBackofficeCounts } from '@/lib/backoffice-counts';
import { toUserError } from '@/lib/user-error';
import { formatCurrency, formatDate } from '@/lib/utils';
import { useNotificationStore } from '@/store/notifications';
import { PROBLEM_ANSWERS, PROBLEM_REASONS } from '@domain/order-problem';
import {
  closeAdminProblem, listAdminProblems, type AdminProblem, type ProblemQueue,
} from '@services/supabase/order-problems';
import { LoadError } from '../components/LoadError';
import type { CaseRef } from './CaseDrawer';

const QUEUES: readonly ProblemQueue[] = ['todo', 'shop', 'done'];

const EMPTY: Record<ProblemQueue, { title: string; description: string }> = {
  todo: {
    title: 'Rien à traiter',
    description: 'Arrivent ici : les commandes jamais reçues, les réponses contestées et les boutiques silencieuses depuis 24 h.',
  },
  shop: {
    title: 'Aucun problème en cours',
    description: 'Les boutiques ont 24 h pour répondre, puis le client confirme que c’est réglé.',
  },
  done: { title: 'Aucun problème clos', description: 'Les problèmes réglés ou tranchés par ELM restent ici.' },
};

/** Pourquoi ELM doit s'en occuper */
function why(p: AdminProblem): string {
  if (p.status === 'answered') return 'La boutique a répondu, le client n’a pas confirmé';
  if (p.escalated_at) return p.shop_answer ? 'Réponse contestée par le client' : 'Commande jamais reçue';
  return 'Boutique sans réponse';
}

export function ProblemsTab({ businessId, onOpen }: { businessId: string | null; onOpen: (c: CaseRef) => void }) {
  const [queue, setQueue] = useUrlTab<ProblemQueue>('todo', QUEUES, 'file');
  return (
    <div className="space-y-4">
      <Tabs
        tabs={[
          { id: 'todo', label: 'À traiter' },
          { id: 'shop', label: 'Chez la boutique ou le client' },
          { id: 'done', label: 'Réglés et clos' },
        ]}
        value={queue} onChange={setQueue}
      />
      <Queue key={`${queue}-${businessId ?? 'all'}`} queue={queue} businessId={businessId} onOpen={onOpen} />
    </div>
  );
}

function Queue({ queue, businessId, onOpen }: {
  queue: ProblemQueue; businessId: string | null; onOpen: (c: CaseRef) => void;
}) {
  const [rows, setRows] = useState<AdminProblem[]>([]);
  const [closing, setClosing] = useState<AdminProblem | null>(null);
  const { loading, failed, reload } = useAdminLoad(async () => setRows(await listAdminProblems(queue, businessId)));

  if (failed) return <LoadError onRetry={reload} />;
  if (loading) return <SkeletonCard />;
  if (rows.length === 0) return <EmptyState icon={MessageSquareWarning} {...EMPTY[queue]} />;
  return (
    <>
      <ul className="card divide-y divide-surface-border overflow-hidden">
        {rows.map((p) => (
          <li key={p.id} className="p-4 space-y-2 text-sm">
            <div className="flex flex-wrap items-center gap-2">
              <Badge tone={queue === 'todo' ? 'error' : queue === 'shop' ? 'warning' : 'neutral'}>
                {PROBLEM_REASONS[p.reason]}
              </Badge>
              {p.reason === 'not_received' && p.handover_check !== 'code' && (
                <Badge tone="warning">Remise sans code du client</Badge>
              )}
              {p.shop_recent > 1 && <Badge tone="orange">{p.shop_recent} problèmes en 90 jours</Badge>}
              <span className="text-xs text-content-muted md:ml-auto">Signalé le {formatDate(p.created_at)}</span>
            </div>
            <p className="font-semibold text-content-primary break-words">
              {p.business_name} · {p.ref}
              {p.total !== null ? ` · ${formatCurrency(Number(p.total), p.currency ?? 'XOF')}` : ' · commande supprimée'}
            </p>
            <p className="text-content-secondary">
              {[p.customer_name, p.customer_phone].filter(Boolean).join(' · ') || 'Client non renseigné'}
            </p>
            {p.details && <p className="text-content-primary break-words">Client : « {p.details} »</p>}
            {p.shop_answer && (
              <p className="text-content-primary break-words">
                Boutique : {[PROBLEM_ANSWERS[p.shop_answer], p.shop_message].filter(Boolean).join('. ')}
              </p>
            )}
            {p.client_reply && <p className="text-content-primary break-words">Client ensuite : « {p.client_reply} »</p>}
            {p.elm_message && <p className="text-content-primary break-words">Décision d’ELM : {p.elm_message}</p>}
            {queue === 'todo' && <p className="text-status-error">{why(p)} (attente depuis le {formatDate(p.waiting_since)})</p>}
            {queue === 'done' && !p.elm_message && <p className="text-status-success">Réglé selon le client</p>}
            <div className="flex flex-wrap gap-2 pt-1">
              <Button variant="secondary" size="lg" onClick={() => onOpen({ type: 'order', id: p.order_id })}>
                Ouvrir le dossier
              </Button>
              {queue !== 'done' && (
                <Button variant="ghost" size="lg" onClick={() => setClosing(p)}>Clore avec une décision</Button>
              )}
            </div>
          </li>
        ))}
      </ul>
      {closing && (
        <CloseModal
          problem={closing} onClose={() => setClosing(null)}
          onDone={() => { setClosing(null); refreshBackofficeCounts(); void reload(); }}
        />
      )}
    </>
  );
}

function CloseModal({ problem, onClose, onDone }: { problem: AdminProblem; onClose: () => void; onDone: () => void }) {
  const { success } = useNotificationStore();
  const [message, setMessage] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function save() {
    setSaving(true);
    setError('');
    try {
      await closeAdminProblem(problem.order_id, message);
      success('Problème clos, le client est prévenu.');
      onDone();
    } catch (err) {
      setError(toUserError(err));
      setSaving(false);
    }
  }

  return (
    <Modal size="sm" title={`Clore le problème ${problem.ref}`} onClose={onClose}>
      <div className="space-y-4">
        <Textarea
          label="Décision d’ELM" value={message} maxLength={500} rows={4} disabled={saving}
          onChange={(e) => setMessage(e.target.value)} error={error || undefined}
          hint="Lue par le client et la boutique. Définitif : le client ne pourra plus signaler de problème sur cette commande."
        />
        <Button className="w-full h-12" loading={saving} disabled={message.trim().length < 5} onClick={save}>
          Clore et prévenir le client
        </Button>
      </div>
    </Modal>
  );
}
