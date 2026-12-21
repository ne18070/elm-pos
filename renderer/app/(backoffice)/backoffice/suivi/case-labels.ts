import type { BadgeTone } from '@/components/ui/Badge';
import { DELIVERY_FAILED_REASONS, DELIVERY_STATUS_LABEL, handoverPlaceLabel } from '@/lib/order-delivery';
import { formatCurrency, formatDate } from '@/lib/utils';
import { PROBLEM_ANSWERS, PROBLEM_REASONS } from '@domain/order-problem';
import type { ActorKind, CaseEvent, CaseType } from '@services/supabase/support-cases';

export const CASE_TYPE_LABEL: Record<CaseType, string> = {
  order: 'Commande', service_order: 'Ordre de travail', appointment: 'Rendez-vous',
};

const STATUS: Record<CaseType, Record<string, { label: string; tone: BadgeTone }>> = {
  order: {
    pending:   { label: 'En attente de paiement', tone: 'warning' },
    paid:      { label: 'Payée', tone: 'success' },
    cancelled: { label: 'Annulée', tone: 'error' },
    refunded:  { label: 'Remboursée', tone: 'purple' },
  },
  service_order: {
    attente:  { label: 'En attente', tone: 'warning' },
    en_cours: { label: 'En cours', tone: 'info' },
    pause:    { label: 'En pause', tone: 'neutral' },
    termine:  { label: 'Terminé', tone: 'teal' },
    paye:     { label: 'Payé', tone: 'success' },
    annule:   { label: 'Annulé', tone: 'error' },
  },
  appointment: {
    requested: { label: 'Demandé', tone: 'warning' },
    proposed:  { label: 'Autre créneau proposé', tone: 'info' },
    confirmed: { label: 'Confirmé', tone: 'success' },
    declined:  { label: 'Refusé', tone: 'error' },
    cancelled: { label: 'Annulé', tone: 'error' },
    done:      { label: 'Honoré', tone: 'teal' },
    no_show:   { label: 'Client absent', tone: 'neutral' },
  },
};

export function caseStatus(type: CaseType, status: string): { label: string; tone: BadgeTone } {
  if (status === 'deleted') return { label: 'Supprimé', tone: 'error' };
  return STATUS[type][status] ?? { label: status, tone: 'neutral' };
}

export const METHOD_LABEL: Record<string, string> = {
  cash: 'espèces', card: 'carte', mobile_money: 'mobile money', partial: 'partiel',
  lien_paiement: 'lien de paiement', virement: 'virement',
};

export const ACTOR_LABEL: Record<ActorKind, string> = {
  member: 'Équipe de la boutique', elm: 'ELM', client: 'Client ou lien public', server: 'Automatique',
};

const FIELD_LABEL: Record<string, string> = {
  status: 'Statut', delivery_status: 'Livraison', total: 'Total', discount_amount: 'Remise',
  customer_name: 'Client', client_name: 'Client', customer_phone: 'Téléphone', client_phone: 'Téléphone',
  delivery_address: 'Adresse', livreur_id: 'Livreur', paid_amount: 'Montant payé', payment_method: 'Paiement',
  assigned_name: 'Technicien', notes: 'Notes', scheduled_at: 'Créneau', shop_message: 'Message de la boutique',
  amount: 'Montant', method: 'Moyen',
};

const MONEY = new Set(['total', 'discount_amount', 'paid_amount', 'amount']);

interface Context { type: CaseType; currency: string; livreurs?: Record<string, string> | null }

function fieldValue(field: string, value: unknown, ctx: Context): string {
  if (value === null || value === undefined || value === '') return 'vide';
  const text = String(value);
  if (MONEY.has(field)) return formatCurrency(Number(value), ctx.currency);
  if (field === 'status') return caseStatus(ctx.type, text).label;
  if (field === 'delivery_status') return (DELIVERY_STATUS_LABEL as Record<string, string>)[text] ?? text;
  if (field === 'payment_method' || field === 'method') return METHOD_LABEL[text] ?? text;
  if (field === 'livreur_id') return ctx.livreurs?.[text] ?? 'un livreur';
  if (field === 'scheduled_at') return formatDate(text);
  return text;
}

type Change = { from: unknown; to: unknown };
const isChange = (v: unknown): v is Change => typeof v === 'object' && v !== null && 'from' in v && 'to' in v;

function changeLines(details: Record<string, unknown>, ctx: Context): string[] {
  return Object.entries(details)
    .filter((entry): entry is [string, Change] => isChange(entry[1]) && entry[1].from !== entry[1].to)
    .map(([f, c]) => `${FIELD_LABEL[f] ?? f} : ${fieldValue(f, c.from, ctx)} → ${fieldValue(f, c.to, ctx)}`);
}

const LOG_LABEL: Record<string, string> = {
  'order.cancelled': 'Commande annulée', 'order.refunded': 'Commande remboursée', 'order.edited': 'Commande modifiée',
  'order.payment_completed': 'Solde encaissé', 'service_order.updated': 'Ordre de travail modifié',
  'service_order.status_updated': 'Statut mis à jour', 'service_order.paid': 'Ordre de travail encaissé',
  'service_order.cancelled': 'Ordre de travail annulé',
};

const LOG_FIELDS: Record<string, string> = {
  reason: 'Motif', amount: 'Montant', status: 'Statut', total: 'Total', method: 'Moyen',
};

/** Journal de la boutique : valeurs simples seulement (motif, montant, statut…) */
function logLines(details: Record<string, unknown>, ctx: Context): string[] {
  return Object.entries(LOG_FIELDS)
    .filter(([k]) => details[k] !== undefined && details[k] !== null && typeof details[k] !== 'object')
    .map(([k, label]) => `${label} : ${fieldValue(k, details[k], ctx)}`);
}

export function describeEvent(e: Pick<CaseEvent, 'event' | 'details'>, ctx: Context): {
  title: string; lines: string[]; tone: BadgeTone;
} {
  const d = e.details;
  const money = (v: unknown) => formatCurrency(Number(v ?? 0), ctx.currency);
  const method = METHOD_LABEL[String(d.method ?? '')] ?? String(d.method ?? '');
  switch (e.event) {
    case 'created':
      return { title: 'Création', lines: [], tone: 'brand' };
    case 'changed':
      return { title: 'Modification', lines: changeLines(d, ctx), tone: 'info' };
    case 'deleted':
      return { title: 'Suppression', lines: [], tone: 'error' };
    case 'payment':
      return {
        title: `Paiement de ${money(d.amount)}`,
        lines: [method, d.reference ? `Réf. ${d.reference}` : ''].filter(Boolean),
        tone: 'success',
      };
    case 'payment_changed':
      return { title: 'Paiement modifié après coup', lines: changeLines(d, ctx), tone: 'error' };
    case 'payment_deleted':
      return { title: `Paiement de ${money(d.amount)} supprimé`, lines: [method].filter(Boolean), tone: 'error' };
    case 'handover': {
      const tries = Number(d.wrong_attempts ?? 0);
      const lines = [
        d.reason ? `Motif : ${d.reason}` : '',
        tries > 0 ? `${tries} code${tries > 1 ? 's' : ''} incorrect${tries > 1 ? 's' : ''} avant` : '',
      ].filter(Boolean);
      if (d.check === 'code') return { title: 'Remise prouvée : code du client saisi', lines, tone: 'success' };
      if (d.check === 'no_code') return { title: 'Livrée sans le code du client', lines, tone: 'warning' };
      return { title: 'Livrée sans que le code soit demandé', lines, tone: 'warning' };
    }
    case 'handover_location': {
      const location = { latitude: Number(d.latitude), longitude: Number(d.longitude), accuracy: Number(d.accuracy ?? 0) };
      return {
        title: 'Position du livreur à « Livrée »',
        lines: [
          handoverPlaceLabel({
            handover_location: location,
            handover_distance_m: d.distance_m == null ? null : Number(d.distance_m),
          }),
          `${location.latitude}, ${location.longitude}`,
        ],
        tone: 'info',
      };
    }
    case 'delivery_failed':
      return {
        title: `Non livrée (tentative ${d.attempt})`,
        lines: [(DELIVERY_FAILED_REASONS as Record<string, string>)[String(d.reason)] ?? String(d.reason), d.note ? String(d.note) : ''].filter(Boolean),
        tone: 'warning',
      };
    case 'delivery_relaunched':
      return { title: 'Livraison relancée par la boutique', lines: [], tone: 'info' };
    case 'delivery_arriving':
      return { title: 'Le livreur a annoncé « J\'arrive »', lines: [], tone: 'info' };
    case 'problem_reported':
      return {
        title: 'Problème signalé par le client',
        lines: [(PROBLEM_REASONS as Record<string, string>)[String(d.reason)] ?? String(d.reason), d.text ? String(d.text) : ''].filter(Boolean),
        tone: 'error',
      };
    case 'problem_answered':
      return {
        title: 'Réponse de la boutique au problème',
        lines: [(PROBLEM_ANSWERS as Record<string, string>)[String(d.answer)] ?? String(d.answer), d.text ? String(d.text) : ''].filter(Boolean),
        tone: 'info',
      };
    case 'problem_reopened':
      return { title: 'Le client dit que ce n\'est pas réglé', lines: d.text ? [String(d.text)] : [], tone: 'error' };
    case 'problem_solved':
      return { title: 'Problème réglé selon le client', lines: [], tone: 'success' };
    case 'problem_closed':
      return { title: 'Problème clos par ELM', lines: d.text ? [String(d.text)] : [], tone: 'purple' };
    case 'handover_wrong_code':
      return { title: `Code de livraison incorrect (essai ${d.attempt})`, lines: [], tone: 'error' };
    case 'refund':
      return { title: `Remboursement de ${money(d.amount)}`, lines: d.reason ? [`Motif : ${d.reason}`] : [], tone: 'purple' };
    case 'client_notified': {
      // « étape:repère » : étape qui peut se répéter (frais, tentatives de livraison)
      const state = String(d.state).split(':')[0];
      const label = state === 'delivery_fee' ? 'frais de livraison fixés'
        : state === 'delivery_failed' ? 'livraison non aboutie'
        : state === 'arriving' ? 'le livreur arrive'
        : state === 'problem' ? 'réponse au problème signalé'
        : (DELIVERY_STATUS_LABEL as Record<string, string>)[state] ?? STATUS.order[state]?.label ?? state;
      return { title: `Client notifié : ${label}`, lines: [], tone: 'neutral' };
    }
    case 'review':
      return { title: `Avis du client : ${d.rating} / 5`, lines: d.comment ? [String(d.comment)] : [], tone: 'orange' };
    case 'note':
      return { title: 'Note interne', lines: [String(d.text ?? '')], tone: 'warning' };
    default:
      return { title: LOG_LABEL[String(d.action)] ?? String(d.action), lines: logLines(d, ctx), tone: 'neutral' };
  }
}
