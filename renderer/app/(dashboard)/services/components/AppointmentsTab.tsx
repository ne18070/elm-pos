'use client';

import { useCallback, useEffect, useMemo, useState } from 'react';
import { CalendarClock, CalendarCheck, History, Phone } from 'lucide-react';
import { Badge, Button, EmptyState, Input, Modal, SkeletonRows, Textarea, type BadgeTone } from '@/components/ui';
import { useNotificationStore } from '@/store/notifications';
import { useConfirm } from '@/components/shared/ConfirmDialog';
import { cn } from '@/lib/utils';
import {
  type Appointment,
  type AppointmentAction,
  type AppointmentStatus,
  SLOT_DEFAULT_TIME,
  SLOT_LABELS,
  STATUS_LABELS,
  getAppointments,
  respondAppointment,
} from '@services/supabase/appointments';
import { closeAppointmentAlert } from '@/lib/alert-cleanup';

type Filter = 'todo' | 'upcoming' | 'past';

const TONE: Record<AppointmentStatus, BadgeTone> = {
  requested: 'warning',
  proposed:  'info',
  confirmed: 'success',
  declined:  'error',
  cancelled: 'neutral',
  done:      'neutral',
  no_show:   'error',
};

const fmtDay = (d: Date) =>
  d.toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long' });
const fmtWhen = (iso: string) => {
  const d = new Date(iso);
  return `${fmtDay(d)} à ${d.toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' })}`;
};
/** « mardi 3 décembre, matin » / « …, 14:30 » */
const requestedLabel = (a: Appointment) =>
  `${fmtDay(new Date(`${a.requested_date}T12:00:00`))}, ${
    a.requested_slot === 'exact' && a.requested_time ? a.requested_time.slice(0, 5) : SLOT_LABELS[a.requested_slot].toLowerCase()
  }`;

/** Rendez-vous confirmé encore à venir (2 h de marge après l'heure) */
const isUpcoming = (a: Appointment) =>
  a.status === 'confirmed' && (!a.scheduled_at || new Date(a.scheduled_at).getTime() > Date.now() - 2 * 3_600_000);

export function AppointmentsTab({ businessId }: { businessId: string }) {
  const { error: notifError } = useNotificationStore();
  const [items, setItems] = useState<Appointment[] | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [filter, setFilter] = useState<Filter>('todo');
  const [selected, setSelected] = useState<Appointment | null>(null);

  const load = useCallback(async () => {
    if (!businessId) return;
    try {
      setItems(await getAppointments(businessId));
      setLoadError(null);
    } catch (err) {
      const msg = err instanceof Error ? err.message : '';
      setLoadError(/relation .*appointments.* does not exist/i.test(msg)
        ? 'Les rendez-vous ne sont pas encore activés (migration 185 à appliquer).'
        : 'Impossible de charger les rendez-vous. Vérifiez votre connexion.');
      notifError('Rendez-vous indisponibles');
    }
  }, [businessId, notifError]);

  useEffect(() => { load(); }, [load]);

  const groups = useMemo(() => {
    const all = items ?? [];
    return {
      todo: all.filter((a) => a.status === 'requested' || a.status === 'proposed')
        .sort((a, b) => a.requested_date.localeCompare(b.requested_date)),
      upcoming: all.filter(isUpcoming)
        .sort((a, b) => (a.scheduled_at ?? '').localeCompare(b.scheduled_at ?? '')),
      past: all.filter((a) => !['requested', 'proposed'].includes(a.status) && !isUpcoming(a)),
    };
  }, [items]);
  const pending = groups.todo.filter((a) => a.status === 'requested').length;
  const visible = groups[filter];

  return (
    <div className="flex-1 overflow-y-auto p-4">
      <div className="max-w-3xl mx-auto space-y-4">
        <div className="flex flex-wrap gap-2">
          {([
            ['todo', 'À traiter', CalendarClock, pending],
            ['upcoming', 'À venir', CalendarCheck, groups.upcoming.length],
            ['past', 'Passés', History, 0],
          ] as const).map(([key, label, Icon, count]) => (
            <button
              key={key}
              type="button"
              onClick={() => setFilter(key)}
              className={cn(
                'inline-flex items-center gap-2 min-h-[44px] px-4 rounded-xl text-sm font-semibold border transition-colors',
                filter === key
                  ? 'bg-brand-500/15 text-content-brand border-brand-500/50'
                  : 'border-surface-border text-content-secondary hover:bg-surface-hover',
              )}
            >
              <Icon className="w-4 h-4" />
              {label}
              {count > 0 && <Badge tone={key === 'todo' ? 'warning' : 'neutral'}>{count}</Badge>}
            </button>
          ))}
        </div>

        {items === null && !loadError && <SkeletonRows rows={5} />}
        {loadError && (
          <EmptyState icon={CalendarClock} title="Rendez-vous indisponibles" description={loadError}
            action={<Button variant="secondary" onClick={load}>Réessayer</Button>} />
        )}

        {items !== null && !loadError && (visible.length === 0 ? (
          <EmptyState
            icon={CalendarClock}
            title={filter === 'todo' ? 'Aucune demande en attente' : filter === 'upcoming' ? 'Aucun rendez-vous à venir' : 'Aucun rendez-vous passé'}
            description={filter === 'todo'
              ? 'Vos clients demandent un rendez-vous depuis votre page de prestations dans l’app ELM Boutique. Les demandes arrivent ici.'
              : undefined}
          />
        ) : (
          <ul className="divide-y divide-surface-border rounded-2xl border border-surface-border bg-surface-card overflow-hidden">
            {visible.map((a) => (
              <li key={a.id}>
                <button
                  type="button"
                  onClick={() => setSelected(a)}
                  className="w-full text-left flex items-center gap-3 px-4 py-3 min-h-[64px] hover:bg-surface-hover transition-colors"
                >
                  <div className="flex-1 min-w-0">
                    <p className="font-semibold text-content-primary truncate">{a.client_name}</p>
                    <p className="text-sm text-content-secondary truncate">
                      {(a.status === 'confirmed' || a.status === 'proposed') && a.scheduled_at
                        ? fmtWhen(a.scheduled_at)
                        : requestedLabel(a)}
                      {a.service_name ? ` · ${a.service_name}` : ''}
                    </p>
                  </div>
                  <Badge tone={TONE[a.status]}>{STATUS_LABELS[a.status]}</Badge>
                </button>
              </li>
            ))}
          </ul>
        ))}
      </div>

      {selected && (
        <AppointmentModal
          appointment={selected}
          onClose={() => setSelected(null)}
          onDone={() => { setSelected(null); load(); }}
        />
      )}
    </div>
  );
}

function AppointmentModal({ appointment: a, onClose, onDone }: {
  appointment: Appointment;
  onClose: () => void;
  onDone: () => void;
}) {
  const { success, error: notifError } = useNotificationStore();
  const { askConfirm, ConfirmDialog } = useConfirm();
  const initial = a.scheduled_at ? new Date(a.scheduled_at) : null;
  const [date, setDate] = useState(
    initial ? initial.toLocaleDateString('sv-SE') : a.requested_date,
  );
  const [time, setTime] = useState(
    initial
      ? initial.toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' })
      : a.requested_slot === 'exact' && a.requested_time ? a.requested_time.slice(0, 5) : SLOT_DEFAULT_TIME[a.requested_slot],
  );
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState<AppointmentAction | null>(null);

  const canAnswer = ['requested', 'proposed', 'confirmed'].includes(a.status);
  const scheduled = new Date(`${date}T${time}:00`);
  const validWhen = !Number.isNaN(scheduled.getTime()) && scheduled.getTime() > Date.now();

  async function act(action: AppointmentAction) {
    setBusy(action);
    try {
      await respondAppointment(a.id, action, {
        scheduledAt: action === 'confirm' || action === 'propose' ? scheduled : undefined,
        message,
      });
      void closeAppointmentAlert(a.id);
      success({
        confirm: 'Rendez-vous confirmé, le client est prévenu',
        propose: 'Proposition envoyée au client',
        decline: 'Demande refusée, le client est prévenu',
        done:    'Rendez-vous marqué effectué',
        no_show: 'Client marqué absent',
      }[action]);
      onDone();
    } catch (err) {
      notifError(err instanceof Error ? err.message : 'Action impossible');
    } finally {
      setBusy(null);
    }
  }

  return (
    <Modal title={a.client_name} onClose={onClose} size="md">
      <div className="space-y-4">
        <div className="flex items-center justify-between gap-3">
          <Badge tone={TONE[a.status]}>{STATUS_LABELS[a.status]}</Badge>
          <a href={`tel:${a.client_phone}`} className="inline-flex items-center gap-1.5 min-h-[44px] text-sm font-semibold text-content-brand">
            <Phone className="w-4 h-4" /> {a.client_phone}
          </a>
        </div>
        <div className="rounded-xl bg-surface-input p-3 text-sm space-y-1">
          <p><span className="text-content-muted">Demande : </span>{requestedLabel(a)}</p>
          {a.service_name && <p><span className="text-content-muted">Prestation : </span>{a.service_name}</p>}
          {a.client_note && <p className="italic text-content-secondary">« {a.client_note} »</p>}
          {a.scheduled_at && <p><span className="text-content-muted">Horaire actuel : </span>{fmtWhen(a.scheduled_at)}</p>}
          {a.shop_message && <p><span className="text-content-muted">Votre message : </span>{a.shop_message}</p>}
        </div>

        {canAnswer && (
          <>
            <div className="grid grid-cols-2 gap-3">
              <Input id="rdv-date" label="Jour" type="date" value={date} onChange={(e) => setDate(e.target.value)} />
              <Input id="rdv-time" label="Heure" type="time" value={time} onChange={(e) => setTime(e.target.value)}
                error={!validWhen ? 'Choisissez un horaire à venir.' : undefined} />
            </div>
            <Textarea id="rdv-msg" label="Message au client (optionnel)" rows={2} maxLength={300}
              placeholder="Ex : prévoir 1 h, apportez la carte grise…"
              value={message} onChange={(e) => setMessage(e.target.value)} />
            <div className="flex flex-col sm:flex-row gap-2">
              <Button className="flex-1" loading={busy === 'confirm'} disabled={!validWhen || !!busy} onClick={() => act('confirm')}>
                {a.status === 'confirmed' ? 'Déplacer à cet horaire' : 'Confirmer cet horaire'}
              </Button>
              {a.status !== 'confirmed' && (
                <Button variant="secondary" className="flex-1" loading={busy === 'propose'} disabled={!validWhen || !!busy} onClick={() => act('propose')}>
                  Proposer cet horaire
                </Button>
              )}
            </div>
            {a.status !== 'confirmed' && (
              <Button variant="ghost" className="w-full text-status-error" loading={busy === 'decline'} disabled={!!busy} onClick={() => askConfirm(
                `Refuser la demande de ${a.client_name} ?
Le client sera prévenu et la demande sera close.`,
                () => act('decline'),
                { confirmLabel: 'Refuser la demande' },
              )}>
                Refuser la demande
              </Button>
            )}
          </>
        )}

        {a.status === 'confirmed' && (
          <div className="flex gap-2 pt-2 border-t border-surface-border">
            <Button variant="secondary" className="flex-1" loading={busy === 'done'} disabled={!!busy} onClick={() => act('done')}>Effectué</Button>
            <Button variant="ghost" className="flex-1" loading={busy === 'no_show'} disabled={!!busy} onClick={() => act('no_show')}>Client absent</Button>
          </div>
        )}
      </div>
      <ConfirmDialog />
    </Modal>
  );
}
