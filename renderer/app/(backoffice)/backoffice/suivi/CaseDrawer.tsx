'use client';

import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import { Bell, MessageCircle, Phone } from 'lucide-react';
import { Badge, Button, EmptyState, SkeletonCard, Textarea } from '@/components/ui';
import { SideDrawer } from '@/components/ui/SideDrawer';
import { useNotificationStore } from '@/store/notifications';
import { toUserError } from '@/lib/user-error';
import { formatCurrency, formatDate } from '@/lib/utils';
import { normalizeWhatsAppPhone } from '@/lib/whatsapp-direct';
import { addCaseNote, getCase, type CaseType, type SupportCase } from '@services/supabase/support-cases';
import { ACTOR_LABEL, CASE_TYPE_LABEL, METHOD_LABEL, caseStatus, describeEvent } from './case-labels';

export interface CaseRef { type: CaseType; id: string }

function Contact({ title, name, phone, extra }: { title: string; name: string; phone: string | null; extra?: string }) {
  return (
    <div className="rounded-xl bg-surface-input p-4 space-y-2">
      <p className="text-xs text-content-muted">{title}</p>
      <p className="font-semibold text-content-primary">{name}</p>
      {extra && <p className="text-xs text-content-secondary break-all">{extra}</p>}
      {phone ? (
        <div className="flex gap-2">
          <a href={`tel:${phone}`} className="btn-secondary inline-flex items-center gap-2 min-h-[44px]">
            <Phone className="w-4 h-4" /> {phone}
          </a>
          <a
            href={`https://wa.me/${normalizeWhatsAppPhone(phone)}`} target="_blank" rel="noopener noreferrer"
            aria-label={`WhatsApp ${name}`} className="btn-secondary inline-flex items-center min-h-[44px]"
          >
            <MessageCircle className="w-4 h-4" />
          </a>
        </div>
      ) : <p className="text-xs text-content-muted">Pas de numéro</p>}
    </div>
  );
}

export function CaseDrawer({ target, onClose }: { target: CaseRef | null; onClose: () => void }) {
  const { success, error: notifError } = useNotificationStore();
  const [data, setData] = useState<SupportCase | null>(null);
  const [failed, setFailed] = useState(false);
  const [note, setNote] = useState('');
  const [saving, setSaving] = useState(false);
  const type = target?.type;
  const id = target?.id;

  const load = useCallback(async () => {
    if (!type || !id) return;
    setFailed(false);
    try {
      const result = await getCase(type, id);
      setData(result);
      setFailed(!result);
    } catch {
      setFailed(true);
    }
  }, [type, id]);

  useEffect(() => {
    setData(null);
    setNote('');
    load();
  }, [load]);

  async function saveNote() {
    if (!type || !id) return;
    setSaving(true);
    try {
      await addCaseNote(type, id, note);
      setNote('');
      success('Note ajoutée.');
      await load();
    } catch (err) {
      notifError(toUserError(err));
    } finally {
      setSaving(false);
    }
  }

  // Réponse d'un dossier ouvert juste avant : jamais affichée sous le nouveau titre
  const c = data && data.entity_id === id ? data : null;
  const e = c?.entity;
  const currency = c?.business.currency ?? 'XOF';
  const text = (v: unknown) => (v === null || v === undefined || v === '' ? null : String(v));
  const date = (v: unknown) => (v ? formatDate(String(v)) : null);
  const money = (v: unknown) => (v === null || v === undefined ? null : formatCurrency(Number(v), currency));
  const asked = text(e?.requested_payment_method);

  const facts: [string, string | null][] = c && e ? [
    ['Total', money(e.total)],
    ['Payé', money(e.amount_paid)],
    ['Paiement demandé', asked && (METHOD_LABEL[asked] ?? asked)],
    ['Objet', text(e.subject)],
    ['Technicien', text(e.assigned_name)],
    ['Livreur', text(e.livreur)],
    ['Adresse', text(e.delivery_address)],
    ['Livrée le', date(e.delivered_at)],
    ['Démarré le', date(e.started_at)],
    ['Terminé le', date(e.finished_at)],
    ['Payé le', date(e.paid_at)],
    ['Annulé le', date(e.cancelled_at)],
    ['Créneau', date(e.scheduled_at)],
    ['Suivi ouvert par le client', e.tracking_views === undefined ? null
      : Number(e.tracking_views) > 0 ? `${e.tracking_views} fois, la dernière le ${date(e.tracking_last_viewed) ?? '?'}`
      : 'Jamais'],
    ['Notes', text(e.notes)],
  ] : [];

  return (
    <SideDrawer
      isOpen={!!target} onClose={onClose} maxWidth="max-w-2xl"
      title={type ? `${CASE_TYPE_LABEL[type]} ${e && type !== 'appointment' ? e.ref : ''}` : ''}
      subtitle={c?.business.name}
    >
      {failed ? (
        <EmptyState
          compact title="Dossier indisponible" description="Il n’existe plus, ou la connexion a échoué."
          action={<Button onClick={load}>Réessayer</Button>}
        />
      ) : !c || !e ? (
        <SkeletonCard />
      ) : (
        <div className="space-y-8 text-sm">
          <div className="space-y-4">
            <Badge tone={caseStatus(c.entity_type, e.status).tone}>{caseStatus(c.entity_type, e.status).label}</Badge>
            <dl className="grid grid-cols-[auto_1fr] gap-x-6 gap-y-2">
              {facts.filter(([, value]) => value).map(([label, value]) => (
                <div key={label} className="contents">
                  <dt className="text-content-muted">{label}</dt>
                  <dd className="text-content-primary break-words">{value}</dd>
                </div>
              ))}
            </dl>
            {c.items.length > 0 && (
              <ul className="rounded-xl border border-surface-border divide-y divide-surface-border">
                {c.items.map((item, i) => (
                  <li key={i} className="flex justify-between gap-4 px-4 py-2.5">
                    <span className="text-content-primary">{item.quantity} × {item.name}</span>
                    <span className="text-content-secondary whitespace-nowrap">{formatCurrency(Number(item.total), currency)}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>

          <div className="grid sm:grid-cols-2 gap-3">
            <Contact title="Client" name={text(e.client_name) ?? 'Sans nom'} phone={text(e.client_phone)} />
            <Contact
              title="Boutique" name={c.business.name} phone={c.business.phone}
              extra={[c.business.owner_name, c.business.owner_email].filter(Boolean).join(' · ')}
            />
          </div>
          <Link
            href={`/backoffice/notifications?business=${c.business.id}`}
            className="btn-secondary inline-flex items-center gap-2 min-h-[44px]"
          >
            <Bell className="w-4 h-4" /> Notifier la boutique
          </Link>

          <section>
            <h4 className="font-semibold text-content-primary mb-4">Historique</h4>
            <ol className="border-l border-surface-border space-y-5">
              {c.events.map((ev, i) => {
                const { title, lines, tone } = describeEvent(ev, { type: c.entity_type, currency, livreurs: c.livreurs });
                const who = ev.actor_name ?? (ev.actor_kind ? ACTOR_LABEL[ev.actor_kind] : null);
                return (
                  <li key={i} className="pl-5 space-y-1">
                    <Badge tone={tone} className="whitespace-normal">{title}</Badge>
                    {lines.map((line, j) => (
                      <p key={j} className="text-content-primary break-words whitespace-pre-wrap">{line}</p>
                    ))}
                    <p className="text-xs text-content-muted">
                      {formatDate(ev.at)}{who && ` · ${who}`}{ev.actor_name && ev.actor_kind === 'elm' && ' (ELM)'}
                    </p>
                  </li>
                );
              })}
            </ol>
          </section>

          <section className="space-y-3">
            <Textarea
              label="Ajouter une note interne" value={note} maxLength={2000}
              onChange={(ev) => setNote(ev.target.value)}
              hint="Visible seulement par ELM : appels passés, accord trouvé, décision."
            />
            <Button size="lg" loading={saving} disabled={note.trim().length < 2} onClick={saveNote}>Enregistrer la note</Button>
          </section>
        </div>
      )}
    </SideDrawer>
  );
}
