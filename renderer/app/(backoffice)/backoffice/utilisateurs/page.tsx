'use client';

import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { Bell, BellOff, History, RefreshCw, ShieldCheck, Smartphone, Store } from 'lucide-react';
import { Badge, Button, EmptyState, Input, Select, SkeletonCard, Tabs } from '@/components/ui';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { formatDate } from '@/lib/utils';
import { useUrlTab } from '@/hooks/useUrlTab';
import {
  APP_USERS_PAGE_SIZE, getAppClient, getAppStats, listAppClients, listAppPartners,
  type AppClientDetail, type AppClientFilter, type AppClientRow, type AppPartnerRow, type AppStats, type Page,
} from '@services/supabase/app-users';

type Tab = 'clients' | 'partners';
const TABS: readonly Tab[] = ['clients', 'partners'];

const PLATFORM: Record<string, string> = { android: 'Android', ios: 'iPhone' };
const platforms = (list: string[] | null) => (list ?? []).map((p) => PLATFORM[p] ?? p).join(', ') || 'Inconnu';

const ROLE: Record<string, string> = {
  owner: 'Propriétaire', admin: 'Administrateur', manager: 'Manager', staff: 'Employé', livreur: 'Livreur',
};

export default function AppUsersPage() {
  const [tab, setTab] = useUrlTab<Tab>('clients', TABS);
  const [stats, setStats] = useState<AppStats | null>(null);
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [filter, setFilter] = useState<AppClientFilter>('all');
  const [page, setPage] = useState(0);
  const [clients, setClients] = useState<Page<AppClientRow> | null>(null);
  const [partners, setPartners] = useState<Page<AppPartnerRow> | null>(null);
  const [failed, setFailed] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);
  const [selected, setSelected] = useState<AppClientRow | null>(null);

  useEffect(() => {
    const timer = setTimeout(() => { setQuery(search); setPage(0); }, 300);
    return () => clearTimeout(timer);
  }, [search]);

  useEffect(() => {
    getAppStats().then(setStats).catch(() => setStats(null));
  }, [refreshKey]);

  useEffect(() => {
    let stale = false;
    setFailed(false);
    const request = tab === 'clients'
      ? listAppClients(query, filter, page).then((r) => { if (!stale) setClients(r); })
      : listAppPartners(query, page).then((r) => { if (!stale) setPartners(r); });
    request.catch(() => { if (!stale) setFailed(true); });
    return () => { stale = true; };
  }, [tab, query, filter, page, refreshKey]);

  const current = tab === 'clients' ? clients : partners;
  const pages = Math.max(1, Math.ceil((current?.total ?? 0) / APP_USERS_PAGE_SIZE));

  const kpis = [
    { label: 'Comptes clients', value: stats?.clients, hint: stats ? `+${stats.new_7d} en 7 jours` : '' },
    { label: 'Actifs (30 jours)', value: stats?.active_30d, hint: '' },
    { label: 'Numéro vérifié', value: stats?.verified, hint: '' },
    { label: 'Joignables par notification', value: stats?.reachable, hint: '' },
    { label: 'Comptes boutique', value: stats?.partners, hint: '' },
  ];

  return (
    <div className="p-4 md:p-8 space-y-6 pb-32">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h1 className="text-2xl font-black text-content-primary tracking-tight uppercase">Utilisateurs de l’app</h1>
          <p className="text-content-muted text-sm mt-1">
            Clients et équipes des boutiques qui utilisent l’app mobile ELM Boutique.
          </p>
        </div>
        <Button variant="secondary" size="lg" icon={<RefreshCw className="w-4 h-4" />} onClick={() => setRefreshKey((k) => k + 1)}>
          Actualiser
        </Button>
      </div>

      <div className="grid grid-cols-2 lg:grid-cols-5 gap-3">
        {kpis.map((k) => (
          <div key={k.label} className="card p-4">
            <p className="text-xs text-content-muted">{k.label}</p>
            <p className="text-2xl font-black text-content-primary mt-1">{k.value ?? '…'}</p>
            {k.hint && <p className="text-xs text-content-secondary">{k.hint}</p>}
          </div>
        ))}
      </div>

      <Tabs
        tabs={[{ id: 'clients', label: 'Clients', icon: Smartphone }, { id: 'partners', label: 'Boutiques', icon: Store }]}
        value={tab}
        onChange={(t) => { setTab(t); setPage(0); }}
      />

      <div className="flex flex-col md:flex-row gap-3">
        <Input
          label="Rechercher" containerClassName="flex-1" className="min-h-[44px]"
          value={search} onChange={(e) => setSearch(e.target.value)}
          placeholder={tab === 'clients' ? 'Nom ou numéro de téléphone' : 'Nom, e-mail ou établissement'}
        />
        {tab === 'clients' && (
          <Select
            label="Afficher" containerClassName="md:w-64" className="min-h-[44px]" value={filter}
            onChange={(e) => { setFilter(e.target.value as AppClientFilter); setPage(0); }}
          >
            <option value="all">Tous les clients</option>
            <option value="verified">Numéro vérifié</option>
            <option value="unverified">Numéro non vérifié</option>
            <option value="unreachable">Sans notifications</option>
          </Select>
        )}
      </div>

      {failed ? (
        <EmptyState
          icon={Smartphone} title="Chargement impossible"
          description="Vérifiez la connexion et que la migration 210 est appliquée, puis réessayez."
          action={<Button onClick={() => setRefreshKey((k) => k + 1)}>Réessayer</Button>}
        />
      ) : !current ? (
        <SkeletonCard />
      ) : current.rows.length === 0 ? (
        <EmptyState
          icon={Smartphone}
          title={query || filter !== 'all' ? 'Personne ne correspond' : 'Aucun utilisateur pour le moment'}
          description={
            query ? 'Essayez une partie du nom ou du numéro.'
            : tab === 'clients' ? 'Un client apparaît ici dès qu’il crée son compte dans l’app.'
            : 'Une boutique apparaît ici quand elle ouvre l’espace partenaire et autorise les notifications.'
          }
        />
      ) : (
        <ul className="card divide-y divide-surface-border overflow-hidden">
          {tab === 'clients'
            ? clients!.rows.map((c) => (
                <li key={c.id}>
                  <button
                    onClick={() => setSelected(c)}
                    className="w-full text-left p-4 flex flex-col md:flex-row md:items-center gap-2 md:gap-4 hover:bg-surface-hover transition-colors"
                  >
                    <div className="flex-1 min-w-0">
                      <p className="font-semibold text-content-primary truncate">{c.display_name}</p>
                      <p className="text-sm text-content-secondary">{c.declared_phone}</p>
                    </div>
                    <div className="flex flex-wrap gap-2">
                      {c.verified ? <Badge tone="success">Vérifié</Badge> : <Badge tone="warning">À vérifier</Badge>}
                      {!c.reachable && <Badge>Sans notifications</Badge>}
                      {c.shops > 0 && <Badge tone="info">{c.shops} boutique{c.shops > 1 ? 's' : ''}</Badge>}
                    </div>
                    <p className="text-xs text-content-muted md:w-56 md:text-right">
                      {c.last_seen_at ? `Vu le ${formatDate(c.last_seen_at)}` : 'Aucun téléphone connecté'}
                      <br />{platforms(c.platforms)}
                    </p>
                  </button>
                </li>
              ))
            : partners!.rows.map((p) => (
                <li key={`${p.user_id}-${p.business_id}`} className="p-4 flex flex-col md:flex-row md:items-center gap-2 md:gap-4">
                  <div className="flex-1 min-w-0">
                    <p className="font-semibold text-content-primary truncate">{p.business_name}</p>
                    <p className="text-sm text-content-secondary truncate">{p.full_name || p.email} · {p.email}</p>
                  </div>
                  {p.role ? <Badge tone="info">{ROLE[p.role] ?? p.role}</Badge> : <Badge tone="warning">Plus dans l’équipe</Badge>}
                  <p className="text-xs text-content-muted md:w-56 md:text-right">
                    Vu le {formatDate(p.last_seen_at)}<br />{platforms(p.platforms)}
                  </p>
                  <div className="flex gap-2">
                    <Link href={`/backoffice/suivi?business=${p.business_id}`} className="btn-secondary inline-flex items-center gap-2 min-h-[44px]">
                      <History className="w-4 h-4" /> Activité
                    </Link>
                    <Link href={`/backoffice/notifications?business=${p.business_id}`} className="btn-secondary inline-flex items-center gap-2 min-h-[44px]">
                      <Bell className="w-4 h-4" /> Notifier
                    </Link>
                  </div>
                </li>
              ))}
        </ul>
      )}

      {current && current.total > APP_USERS_PAGE_SIZE && (
        <div className="flex items-center justify-between">
          <Button variant="secondary" size="lg" disabled={page === 0} onClick={() => setPage((p) => p - 1)}>Précédent</Button>
          <span className="text-sm text-content-secondary">Page {page + 1} / {pages} · {current.total} au total</span>
          <Button variant="secondary" size="lg" disabled={page + 1 >= pages} onClick={() => setPage((p) => p + 1)}>Suivant</Button>
        </div>
      )}

      <ClientDrawer client={selected} onClose={() => setSelected(null)} />
    </div>
  );
}

function ClientDrawer({ client, onClose }: { client: AppClientRow | null; onClose: () => void }) {
  const [detail, setDetail] = useState<AppClientDetail | null>(null);
  const [failed, setFailed] = useState(false);
  const id = client?.id;

  const load = useCallback(() => {
    setDetail(null);
    setFailed(false);
    if (!id) return () => {};
    let stale = false;
    getAppClient(id)
      .then((d) => { if (!stale) { setDetail(d); setFailed(!d); } })
      .catch(() => { if (!stale) setFailed(true); });
    return () => { stale = true; };
  }, [id]);
  useEffect(() => load(), [load]);

  const recovery = detail ? [
    detail.has_recovery_code && 'code de secours',
    detail.passkeys > 0 && `${detail.passkeys} clé${detail.passkeys > 1 ? 's' : ''} d’accès`,
  ].filter(Boolean).join(', ') : '';

  return (
    <SideDrawer
      isOpen={!!client} onClose={onClose} title={client?.display_name ?? ''}
      footer={client && (
        <div className="flex flex-col sm:flex-row gap-3">
          <Link
            href={`/backoffice/suivi?q=${encodeURIComponent(client.declared_phone)}`}
            className="btn-primary inline-flex flex-1 items-center justify-center gap-2 min-h-[44px]"
          >
            <History className="w-4 h-4" /> Voir ses commandes et demandes
          </Link>
          {client.reachable && (
            <Link
              href={`/backoffice/notifications?client=${client.id}`}
              className="btn-secondary inline-flex flex-1 items-center justify-center gap-2 min-h-[44px]"
            >
              <Bell className="w-4 h-4" /> Envoyer une notification
            </Link>
          )}
        </div>
      )}
    >
      {failed ? (
        <EmptyState compact title="Compte introuvable" description="Il a peut-être été supprimé par le client." action={<Button onClick={load}>Réessayer</Button>} />
      ) : !detail ? (
        <SkeletonCard />
      ) : (
        <div className="space-y-6 text-sm">
          {(detail.watch_until || detail.recovery_available_at || detail.sms_blocked_until) && (
            <div className="rounded-xl border border-status-warning/30 bg-badge-warning text-status-warning p-4 space-y-1">
              {detail.recovery_available_at && <p>Récupération par SMS demandée, possible à partir du {formatDate(detail.recovery_available_at)}.</p>}
              {detail.watch_until && <p>Compte récupéré par SMS : sous surveillance jusqu’au {formatDate(detail.watch_until)}.</p>}
              {detail.sms_blocked_until && <p>Récupération par SMS bloquée jusqu’au {formatDate(detail.sms_blocked_until)}.</p>}
            </div>
          )}

          <dl className="grid grid-cols-[auto_1fr] gap-x-6 gap-y-2">
            <dt className="text-content-muted">Téléphone</dt>
            <dd className="text-content-primary"><a href={`tel:${detail.declared_phone}`} className="underline">{detail.declared_phone}</a></dd>
            <dt className="text-content-muted">Vérification</dt>
            <dd className="text-content-primary flex items-center gap-1.5">
              {detail.phone_verified_at
                ? <><ShieldCheck className="w-4 h-4 text-status-success" /> {formatDate(detail.phone_verified_at)}</>
                : 'Numéro non vérifié'}
            </dd>
            <dt className="text-content-muted">Inscription</dt>
            <dd className="text-content-primary">{formatDate(detail.created_at)}</dd>
            <dt className="text-content-muted">Secours</dt>
            <dd className="text-content-primary">{recovery || 'Aucun autre moyen que le SMS'}</dd>
            <dt className="text-content-muted">Offres ELM</dt>
            <dd className="text-content-primary">{detail.news ? 'Acceptées' : 'Non acceptées'}</dd>
          </dl>

          <section>
            <h4 className="font-semibold text-content-primary mb-2">Téléphones connectés</h4>
            {detail.devices.length === 0 && <p className="text-content-muted">Aucun : le client s’est déconnecté.</p>}
            <ul className="space-y-2">
              {detail.devices.map((d) => (
                <li key={d.id} className="flex items-center justify-between gap-3 rounded-xl bg-surface-input p-3">
                  <div>
                    <p className="text-content-primary">{platforms(d.platform ? [d.platform] : null)}</p>
                    <p className="text-xs text-content-muted">Vu le {formatDate(d.last_seen_at)}</p>
                  </div>
                  <span className="flex items-center gap-1.5 text-xs text-content-secondary">
                    {d.reachable
                      ? <><Bell className="w-4 h-4 text-status-success" /> Notifications actives</>
                      : <><BellOff className="w-4 h-4" /> Notifications coupées</>}
                  </span>
                </li>
              ))}
            </ul>
          </section>

          <section>
            <h4 className="font-semibold text-content-primary mb-2">Boutiques liées</h4>
            {detail.shops.length === 0 && <p className="text-content-muted">Aucune : la liaison se fait à la première commande ou demande.</p>}
            <ul className="space-y-2">
              {detail.shops.map((s) => (
                <li key={`${s.business_id}-${s.phone}`}>
                  <Link
                    href={`/backoffice/suivi?business=${s.business_id}&q=${encodeURIComponent(s.phone)}`}
                    className="flex items-center justify-between gap-3 rounded-xl bg-surface-input hover:bg-surface-hover p-3"
                  >
                    <div>
                      <p className="text-content-primary">{s.name}</p>
                      <p className="text-xs text-content-muted">Liée le {formatDate(s.created_at)} · {s.phone}</p>
                    </div>
                    {s.unlinked_at && <Badge>Déliée</Badge>}
                  </Link>
                </li>
              ))}
            </ul>
          </section>
        </div>
      )}
    </SideDrawer>
  );
}
