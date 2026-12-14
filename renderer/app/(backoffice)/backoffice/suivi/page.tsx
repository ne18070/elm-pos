'use client';

import { useCallback, useEffect, useState } from 'react';
import { AlertTriangle, History, Search } from 'lucide-react';
import { Badge, Button, EmptyState, Input, SkeletonCard, Tabs } from '@/components/ui';
import { formatCurrency, formatDate } from '@/lib/utils';
import { useUrlTab } from '@/hooks/useUrlTab';
import {
  ACTIVITY_PAGE_SIZE, getBusinessOption, listActivity, listBusinessErrors, searchCases,
  type ActivityRow, type BusinessError, type BusinessOption, type CaseRow,
} from '@services/supabase/support-cases';
import { BusinessPicker } from '../components/BusinessPicker';
import { CaseDrawer, type CaseRef } from './CaseDrawer';
import { ACTOR_LABEL, CASE_TYPE_LABEL, caseStatus, describeEvent } from './case-labels';

type Tab = 'search' | 'activity' | 'errors';
const TABS: readonly Tab[] = ['search', 'activity', 'errors'];

/** Recherche portée par l'URL : elle survit au rafraîchissement et se partage */
function writeUrl(q: string, businessId: string | null) {
  const params = new URLSearchParams(window.location.search);
  if (q) params.set('q', q); else params.delete('q');
  if (businessId) params.set('business', businessId); else params.delete('business');
  const qs = params.toString();
  window.history.replaceState(null, '', `${window.location.pathname}${qs ? `?${qs}` : ''}`);
}

export default function SupportTrackingPage() {
  const [tab, setTab] = useUrlTab<Tab>('search', TABS);
  const [ready, setReady] = useState(false);
  const [business, setBusiness] = useState<BusinessOption | null>(null);
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [opened, setOpened] = useState<CaseRef | null>(null);

  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const q = params.get('q') ?? '';
    const id = params.get('business');
    setSearch(q);
    setQuery(q);
    if (!id) { setReady(true); return; }
    getBusinessOption(id).then(setBusiness).catch(() => {}).finally(() => setReady(true));
  }, []);

  useEffect(() => {
    const timer = setTimeout(() => setQuery(search.trim()), 350);
    return () => clearTimeout(timer);
  }, [search]);

  const businessId = business?.id ?? null;
  useEffect(() => { if (ready) writeUrl(query, businessId); }, [ready, query, businessId]);

  return (
    <div className="p-4 md:p-8 space-y-6 pb-32">
      <div>
        <h1 className="text-2xl font-black text-content-primary tracking-tight uppercase">Suivi & litiges</h1>
        <p className="text-content-muted text-sm mt-1">
          Retrouvez une commande, un ordre de travail ou un rendez-vous, et qui a fait quoi dessus.
        </p>
      </div>

      <Tabs
        tabs={[
          { id: 'search', label: 'Rechercher', icon: Search },
          { id: 'activity', label: 'Dernières modifications', icon: History },
          { id: 'errors', label: 'Erreurs techniques', icon: AlertTriangle },
        ]}
        value={tab} onChange={setTab}
      />

      <div className="grid md:grid-cols-2 gap-4">
        {tab === 'search' && (
          <Input
            label="Client ou référence" className="min-h-[44px]" value={search} onChange={(e) => setSearch(e.target.value)}
            placeholder={business ? 'Téléphone, référence ou nom du client' : 'Téléphone, référence ou OT-123'}
          />
        )}
        <BusinessPicker label="Établissement (facultatif)" value={business} onChange={setBusiness} />
      </div>

      {ready && tab === 'search' && <SearchResults query={query} businessId={businessId} onOpen={setOpened} />}
      {ready && tab === 'activity' && <Activity key={businessId ?? 'all'} businessId={businessId} onOpen={setOpened} />}
      {ready && tab === 'errors' && <Errors key={businessId ?? 'all'} businessId={businessId} />}

      <CaseDrawer target={opened} onClose={() => setOpened(null)} />
    </div>
  );
}

function LoadError({ onRetry }: { onRetry: () => void }) {
  return (
    <EmptyState
      icon={AlertTriangle} title="Chargement impossible"
      description="Vérifiez la connexion, puis réessayez."
      action={<Button onClick={onRetry}>Réessayer</Button>}
    />
  );
}

function SearchResults({ query, businessId, onOpen }: {
  query: string; businessId: string | null; onOpen: (c: CaseRef) => void;
}) {
  const [rows, setRows] = useState<CaseRow[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);
  const idle = !query && !businessId;

  useEffect(() => {
    setRows(null);
    setFailed(false);
    if (idle) return;
    let stale = false;
    searchCases(query, businessId)
      .then((r) => { if (!stale) setRows(r); })
      .catch(() => { if (!stale) setFailed(true); });
    return () => { stale = true; };
  }, [query, businessId, idle, attempt]);

  if (idle) {
    return (
      <EmptyState
        icon={Search} title="Commencez par le téléphone du client"
        description="Ou la référence de la commande (8 caractères), le numéro d’ordre de travail, ou choisissez un établissement."
      />
    );
  }
  if (failed) return <LoadError onRetry={() => setAttempt((a) => a + 1)} />;
  if (!rows) return <SkeletonCard />;
  if (rows.length === 0) {
    return (
      <EmptyState
        icon={Search} title="Aucun résultat"
        description={businessId
          ? 'Essayez le téléphone du client ou une partie de son nom.'
          : 'Vérifiez le numéro ou la référence. Pour chercher par nom, choisissez d’abord l’établissement.'}
      />
    );
  }
  return (
    <ul className="card divide-y divide-surface-border overflow-hidden">
      {rows.map((r) => {
        const status = caseStatus(r.entity_type, r.status);
        return (
          <li key={`${r.entity_type}-${r.entity_id}`}>
            <button
              onClick={() => onOpen({ type: r.entity_type, id: r.entity_id })}
              className="w-full text-left p-4 flex flex-col md:flex-row md:items-center gap-2 md:gap-4 hover:bg-surface-hover transition-colors"
            >
              <div className="flex-1 min-w-0">
                <p className="font-semibold text-content-primary truncate">
                  {CASE_TYPE_LABEL[r.entity_type]}{r.entity_type !== 'appointment' && ` ${r.ref}`} · {r.business_name}
                </p>
                <p className="text-sm text-content-secondary truncate">
                  {[r.client_name, r.client_phone].filter(Boolean).join(' · ') || 'Client non renseigné'}
                </p>
              </div>
              <Badge tone={status.tone}>{status.label}</Badge>
              <p className="text-sm text-content-primary md:w-32 md:text-right">
                {r.total !== null && formatCurrency(Number(r.total), r.currency)}
              </p>
              <p className="text-xs text-content-muted md:w-40 md:text-right">{formatDate(r.created_at)}</p>
            </button>
          </li>
        );
      })}
    </ul>
  );
}

function Activity({ businessId, onOpen }: { businessId: string | null; onOpen: (c: CaseRef) => void }) {
  const [rows, setRows] = useState<ActivityRow[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [more, setMore] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);

  const load = useCallback(async (before?: number) => {
    setFailed(false);
    try {
      const page = await listActivity(businessId, before);
      setRows((prev) => (before ? [...(prev ?? []), ...page] : page));
      setMore(page.length === ACTIVITY_PAGE_SIZE);
    } catch {
      setFailed(true);
    }
  }, [businessId]);
  useEffect(() => { load(); }, [load]);

  if (failed) return <LoadError onRetry={() => load()} />;
  if (!rows) return <SkeletonCard />;
  if (rows.length === 0) {
    return (
      <EmptyState
        icon={History} title="Aucune modification enregistrée"
        description="Changements de statut, de prix, de paiement et suppressions s’affichent ici dès qu’ils ont lieu."
      />
    );
  }
  return (
    <div className="space-y-4">
      <ul className="card divide-y divide-surface-border overflow-hidden">
        {rows.map((r) => {
          const { title, lines, tone } = describeEvent(r, { type: r.entity_type, currency: r.businesses?.currency ?? 'XOF' });
          return (
            <li key={r.id}>
              <button
                onClick={() => onOpen({ type: r.entity_type, id: r.entity_id })}
                className="w-full text-left p-4 flex flex-col md:flex-row md:items-center gap-2 md:gap-4 hover:bg-surface-hover transition-colors"
              >
                <Badge tone={tone}>{title}</Badge>
                <div className="flex-1 min-w-0 text-sm">
                  {lines.length > 0 && <p className="text-content-primary break-words">{lines.join(' · ')}</p>}
                  <p className="text-xs text-content-muted">
                    {CASE_TYPE_LABEL[r.entity_type]} · {r.businesses?.name ?? 'Établissement'} · {r.actor_name ?? ACTOR_LABEL[r.actor_kind]}
                  </p>
                </div>
                <p className="text-xs text-content-muted md:w-40 md:text-right">{formatDate(r.created_at)}</p>
              </button>
            </li>
          );
        })}
      </ul>
      {more && (
        <Button
          variant="secondary" size="lg" loading={loadingMore}
          onClick={async () => { setLoadingMore(true); await load(rows[rows.length - 1].id); setLoadingMore(false); }}
        >
          Voir plus
        </Button>
      )}
    </div>
  );
}

function Errors({ businessId }: { businessId: string | null }) {
  const [rows, setRows] = useState<BusinessError[] | null>(null);
  const [failed, setFailed] = useState(false);

  const load = useCallback(() => {
    setFailed(false);
    listBusinessErrors(businessId).then(setRows).catch(() => setFailed(true));
  }, [businessId]);
  useEffect(() => { load(); }, [load]);

  if (failed) return <LoadError onRetry={load} />;
  if (!rows) return <SkeletonCard />;
  if (rows.length === 0) {
    return (
      <EmptyState
        icon={AlertTriangle} title="Aucune erreur récente"
        description="Les erreurs du logiciel (web et caisse) sont gardées 7 jours. Celles de l’app mobile sont dans Firebase Crashlytics."
      />
    );
  }
  return (
    <ul className="card divide-y divide-surface-border overflow-hidden">
      {rows.map((r) => (
        <li key={r.id} className="p-4 space-y-1">
          <div className="flex flex-wrap items-center gap-2">
            <Badge tone="error">{r.category}</Badge>
            <span className="text-sm text-content-secondary">{r.businesses?.name ?? 'Sans établissement'}</span>
            <span className="text-xs text-content-muted md:ml-auto">{formatDate(r.created_at)}</span>
          </div>
          <p className="text-sm text-content-primary break-words">{r.message}</p>
          {r.url && <p className="text-xs text-content-muted break-all">{r.url}</p>}
        </li>
      ))}
    </ul>
  );
}
