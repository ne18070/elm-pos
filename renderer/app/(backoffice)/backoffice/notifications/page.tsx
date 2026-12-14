'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { Bell, Send, X } from 'lucide-react';
import { Badge, Button, EmptyState, Input, Select, SkeletonCard, Textarea, type BadgeTone } from '@/components/ui';
import { ConfirmModal } from '@/components/ui/Modal';
import { useNotificationStore } from '@/store/notifications';
import { formatDate } from '@/lib/utils';
import { getAppClient } from '@services/supabase/app-users';
import { getBusinessOption, type BusinessOption } from '@services/supabase/support-cases';
import {
  BROADCAST_BODY_MAX, BROADCAST_TITLE_MAX, cancelBroadcast, createBroadcast, listBroadcasts, parseShopPath,
  previewBroadcast, runBroadcast, type Broadcast, type BroadcastAudience, type BroadcastKind,
} from '@services/supabase/broadcasts';
import { BusinessPicker } from '../components/BusinessPicker';

type Destination = 'home' | 'shop' | 'account' | 'space' | 'partner';

const AUDIENCE_LABEL: Record<BroadcastAudience, string> = {
  all:      'Tout le monde',
  clients:  'Tous les clients de l’app',
  partners: 'Toutes les boutiques',
  client:   'Un client',
  business: 'Une boutique',
};

const STATUS: Record<Broadcast['status'], { label: string; tone: BadgeTone }> = {
  sending:   { label: 'Non terminée', tone: 'warning' },
  done:      { label: 'Envoyée', tone: 'success' },
  cancelled: { label: 'Arrêtée', tone: 'neutral' },
};

const DESTINATION_PATH: Record<Exclude<Destination, 'shop'>, string> = {
  home: '', account: '/mon-compte', space: '/mon-espace', partner: '/partenaire',
};

const errorText = (err: unknown) => (err instanceof Error ? err.message : 'L’envoi a échoué. Réessayez.');
const plural = (n: number, word: string) => `${n} ${word}${n > 1 ? 's' : ''}`;

export default function BroadcastsPage() {
  const { success, error: notifError } = useNotificationStore();
  const [audience, setAudience] = useState<BroadcastAudience>('clients');
  const [business, setBusiness] = useState<BusinessOption | null>(null);
  const [client, setClient] = useState<{ id: string; name: string } | null>(null);
  const [kind, setKind] = useState<BroadcastKind>('info');
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [destination, setDestination] = useState<Destination>('home');
  const [shopLink, setShopLink] = useState('');
  const [reach, setReach] = useState<{ app: number; web: number } | null>(null);
  const [reachFailed, setReachFailed] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [creating, setCreating] = useState(false);
  const [history, setHistory] = useState<Broadcast[] | null>(null);
  const [historyFailed, setHistoryFailed] = useState(false);
  const [runningId, setRunningId] = useState<string | null>(null);
  const running = useRef(false);

  const load = useCallback(async () => {
    try {
      setHistory(await listBroadcasts());
      setHistoryFailed(false);
    } catch {
      setHistoryFailed(true);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // Ouvert depuis une fiche : ?client=<compte> ou ?business=<établissement>
  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    const clientId = params.get('client');
    const businessId = params.get('business');
    if (clientId) {
      getAppClient(clientId).then((c) => {
        if (!c) return;
        setClient({ id: c.id, name: c.display_name });
        setAudience('client');
      }).catch(() => notifError('Client introuvable.'));
    } else if (businessId) {
      getBusinessOption(businessId).then((b) => {
        if (!b) return;
        setBusiness(b);
        setAudience('business');
      }).catch(() => notifError('Établissement introuvable.'));
    }
  }, [notifError]);

  const targetId = audience === 'client' ? client?.id ?? null : audience === 'business' ? business?.id ?? null : null;
  const needsTarget = (audience === 'client' || audience === 'business') && !targetId;
  const canPromo = audience === 'clients' || audience === 'client';
  const effectiveKind: BroadcastKind = canPromo ? kind : 'info';

  useEffect(() => {
    setReach(null);
    setReachFailed(false);
    if (needsTarget) return;
    let stale = false;
    previewBroadcast(audience, effectiveKind, targetId)
      .then((r) => { if (!stale) setReach(r); })
      .catch(() => { if (!stale) setReachFailed(true); });
    return () => { stale = true; };
  }, [audience, effectiveKind, targetId, needsTarget]);

  const shopPath = destination === 'shop' ? parseShopPath(shopLink) : null;
  const path = destination === 'shop' ? shopPath : DESTINATION_PATH[destination];
  const total = reach ? reach.app + reach.web : 0;
  const ready = title.trim().length >= 3 && body.trim().length >= 3 && path !== null && !needsTarget && total > 0;

  const run = useCallback(async (id: string) => {
    if (running.current) return;
    running.current = true;
    setRunningId(id);
    try {
      const end = await runBroadcast(id, (p) => {
        setHistory((list) => list?.map((b) => (
          b.id === id ? { ...b, sent: p.sent, failed: p.failed, status: p.status } : b
        )) ?? null);
      });
      if (end.status === 'done') success(`Notification envoyée à ${plural(end.sent, 'appareil')}.`);
    } catch (err) {
      notifError(errorText(err));
    } finally {
      running.current = false;
      setRunningId(null);
      load();
    }
  }, [load, notifError, success]);

  async function send() {
    setConfirming(false);
    if (path === null) return;
    setCreating(true);
    try {
      const id = await createBroadcast({
        audience, kind: effectiveKind, title: title.trim(), body: body.trim(), path, targetId,
      });
      setTitle('');
      setBody('');
      await load();
      void run(id);
    } catch (err) {
      notifError(errorText(err));
    } finally {
      setCreating(false);
    }
  }

  async function stop(id: string) {
    try {
      await cancelBroadcast(id);
      success('Envoi arrêté. Les notifications déjà parties ne peuvent pas être reprises.');
    } catch (err) {
      notifError(errorText(err));
    }
    load();
  }

  const reachLabel = needsTarget ? 'Choisissez le destinataire.'
    : reachFailed ? 'Nombre d’appareils indisponible. Rechargez la page.'
    : !reach ? 'Calcul du nombre d’appareils…'
    : total === 0
      ? effectiveKind === 'promo' ? 'Aucun client n’a encore accepté les offres dans l’app.' : 'Aucun appareil joignable.'
    : [reach.app && plural(reach.app, 'téléphone'), reach.web && plural(reach.web, 'navigateur')].filter(Boolean).join(' et ');

  const recipientName = audience === 'client' ? client?.name : audience === 'business' ? business?.name : AUDIENCE_LABEL[audience];

  return (
    <div className="p-4 md:p-8 space-y-8 pb-32">
      <div>
        <h1 className="text-2xl font-black text-content-primary tracking-tight uppercase">Notifications</h1>
        <p className="text-content-muted text-sm mt-1">
          Écrivez aux clients et aux boutiques, sur leur téléphone (app ELM Boutique) ou leur navigateur.
        </p>
      </div>

      <div className="grid lg:grid-cols-[1fr_320px] gap-6 items-start">
        <div className="card p-5 md:p-6 space-y-5">
          <div className="grid md:grid-cols-2 gap-4">
            <Select
              label="Destinataires" className="min-h-[44px]" value={audience}
              onChange={(e) => setAudience(e.target.value as BroadcastAudience)}
            >
              {(['clients', 'partners', 'business', 'all'] as const).map((a) => (
                <option key={a} value={a}>{AUDIENCE_LABEL[a]}</option>
              ))}
              {client && <option value="client">{client.name}</option>}
            </Select>
            {audience === 'business' ? (
              <BusinessPicker label="Boutique" value={business} onChange={setBusiness} />
            ) : canPromo && (
              <Select
                label="Type de message" className="min-h-[44px]" value={kind}
                onChange={(e) => setKind(e.target.value as BroadcastKind)}
                hint={kind === 'promo'
                  ? 'Part seulement aux clients qui ont accepté les offres (règle de l’App Store).'
                  : 'Service, sécurité, panne, suivi d’une commande.'}
              >
                <option value="info">Information</option>
                <option value="promo">Offre ou nouveauté</option>
              </Select>
            )}
          </div>

          <Input
            label="Titre" className="min-h-[44px]" value={title} maxLength={BROADCAST_TITLE_MAX}
            onChange={(e) => setTitle(e.target.value)} hint={`${title.length} / ${BROADCAST_TITLE_MAX}`}
          />
          <Textarea
            label="Message" value={body} maxLength={BROADCAST_BODY_MAX} rows={4}
            onChange={(e) => setBody(e.target.value)} hint={`${body.length} / ${BROADCAST_BODY_MAX}`}
          />

          <div className="grid md:grid-cols-2 gap-4">
            <Select
              label="En touchant la notification" className="min-h-[44px]" value={destination}
              onChange={(e) => setDestination(e.target.value as Destination)}
            >
              <option value="home">Ouvrir l’app</option>
              <option value="shop">Ouvrir une boutique</option>
              <option value="space">Ouvrir « Mon espace » (client)</option>
              <option value="account">Ouvrir « Mon compte client »</option>
              <option value="partner">Ouvrir l’espace partenaire</option>
            </Select>
            {destination === 'shop' && (
              <Input
                label="Lien de la boutique" className="min-h-[44px]" value={shopLink}
                onChange={(e) => setShopLink(e.target.value)} placeholder="https://www.elm-app.click/boutique/…"
                error={shopLink && !shopPath ? 'Collez le lien d’une page /boutique/… ou /services/….' : undefined}
              />
            )}
          </div>

          <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3 pt-4 border-t border-surface-border">
            <p className="text-sm text-content-secondary">{reachLabel}</p>
            <Button
              size="lg" icon={<Send className="w-4 h-4" />} loading={creating}
              disabled={!ready || runningId !== null} onClick={() => setConfirming(true)}
            >
              Envoyer
            </Button>
          </div>
        </div>

        <div>
          <p className="label">Aperçu</p>
          <div className="rounded-2xl border border-surface-border bg-surface-input p-4 flex gap-3">
            <img src="/logo.png" alt="" className="w-10 h-10 rounded-xl bg-white object-contain shrink-0" />
            <div className="min-w-0 text-sm">
              <p className="font-semibold text-content-primary break-words">{title || 'Titre'}</p>
              <p className="text-content-secondary break-words whitespace-pre-wrap">{body || 'Votre message'}</p>
            </div>
          </div>
        </div>
      </div>

      <section className="space-y-3">
        <h2 className="text-lg font-semibold text-content-primary">Derniers envois</h2>
        {historyFailed ? (
          <EmptyState
            compact icon={Bell} title="Historique indisponible"
            description="Vérifiez la connexion, puis réessayez."
            action={<Button onClick={load}>Réessayer</Button>}
          />
        ) : !history ? (
          <SkeletonCard />
        ) : history.length === 0 ? (
          <EmptyState compact icon={Bell} title="Aucune notification envoyée" description="Vos envois et leur résultat apparaîtront ici." />
        ) : (
          <ul className="card divide-y divide-surface-border overflow-hidden">
            {history.map((b) => {
              const active = runningId === b.id;
              return (
                <li key={b.id} className="p-4 space-y-2">
                  <div className="flex flex-wrap items-center gap-2">
                    <p className="font-semibold text-content-primary">{b.title}</p>
                    <Badge tone={active ? 'info' : STATUS[b.status].tone}>{active ? 'Envoi en cours' : STATUS[b.status].label}</Badge>
                    {b.kind === 'promo' && <Badge tone="purple">Offre</Badge>}
                    <span className="text-xs text-content-muted md:ml-auto">{formatDate(b.created_at)}</span>
                  </div>
                  <p className="text-sm text-content-secondary">{b.body}</p>
                  <p className="text-xs text-content-muted">
                    {b.target_label ?? AUDIENCE_LABEL[b.audience]} · {plural(b.sent, 'envoyée')} sur {b.total}
                    {b.failed > 0 && ` · ${b.failed} en échec (app désinstallée ou service indisponible)`}
                  </p>
                  {b.status === 'sending' && (
                    <div className="flex flex-col sm:flex-row sm:items-center gap-3">
                      <div className="flex-1 h-2 rounded-full bg-surface-input overflow-hidden">
                        <div
                          className="h-full bg-brand-600 transition-all"
                          style={{ width: `${b.total ? ((b.sent + b.failed) / b.total) * 100 : 0}%` }}
                        />
                      </div>
                      <div className="flex gap-2">
                        {!active && <Button size="lg" disabled={runningId !== null} onClick={() => run(b.id)}>Reprendre</Button>}
                        <Button variant="secondary" size="lg" icon={<X className="w-4 h-4" />} onClick={() => stop(b.id)}>Arrêter</Button>
                      </div>
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        )}
      </section>

      {confirming && (
        <ConfirmModal
          title={`Envoyer à ${plural(total, 'appareil')} ?`}
          message={`« ${title.trim()} » part à : ${recipientName}. Une notification envoyée ne peut pas être reprise. Gardez cette page ouverte pendant l’envoi.`}
          confirmLabel="Envoyer"
          onConfirm={send}
          onCancel={() => setConfirming(false)}
        />
      )}
    </div>
  );
}
