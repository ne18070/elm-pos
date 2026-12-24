import { isRequestExpired, nightsBetween } from '@domain/hotel-stay';
import { getPublicSiteUrl } from '@/lib/public-links';
import type { HotelReservation, RoomStatus, ReservationStatus, RoomType } from '@services/supabase/hotel';

export type Tab       = 'chambres' | 'reservations' | 'clients' | 'calendrier';
export type PayMethod = 'cash' | 'card' | 'mobile_money';
export type ResFilter = 'requests' | 'active' | 'today' | 'all' | 'dates';

export const ROOM_TYPES: { value: RoomType; label: string }[] = [
  { value: 'simple',    label: 'Simple'    },
  { value: 'double',    label: 'Double'    },
  { value: 'twin',      label: 'Twin'      },
  { value: 'suite',     label: 'Suite'     },
  { value: 'familiale', label: 'Familiale' },
];

export const AMENITIES = ['WiFi', 'TV', 'Climatisation', 'Minibar', 'Salle de bain', 'Coffre-fort', 'Balcon', 'Vue mer'];

export const ID_TYPES = ['CIN', 'Passeport', 'Titre de séjour', 'Autre'];

export function todayStr(): string {
  return new Date().toISOString().slice(0, 10);
}
export function tomorrowStr(): string {
  const d = new Date();
  d.setDate(d.getDate() + 1);
  return d.toISOString().slice(0, 10);
}
export function fmt(date: string): string {
  return new Date(date).toLocaleDateString('fr-FR', { day: '2-digit', month: 'short', year: 'numeric' });
}
export function fmtMoney(amount: number, currency = 'XOF'): string {
  return new Intl.NumberFormat('fr-FR', { style: 'decimal', maximumFractionDigits: 0 }).format(amount) + ' ' + currency;
}

export function roomStatusStyle(status: RoomStatus): string {
  switch (status) {
    case 'available':   return 'border-status-success bg-badge-success text-status-success';
    case 'occupied':    return 'border-brand-700 bg-badge-brand text-content-brand';
    case 'cleaning':    return 'border-status-warning bg-badge-warning text-status-warning';
    case 'maintenance': return 'border-slate-600 bg-slate-800/40 text-content-secondary';
  }
}
export function roomStatusLabel(status: RoomStatus): string {
  switch (status) {
    case 'available':   return 'Disponible';
    case 'occupied':    return 'Occupée';
    case 'cleaning':    return 'Nettoyage';
    case 'maintenance': return 'Maintenance';
  }
}
export function resStatusStyle(status: ReservationStatus): string {
  switch (status) {
    case 'requested':   return 'bg-badge-warning text-status-warning';
    case 'declined':    return 'bg-badge-error text-status-error';
    case 'confirmed':   return 'bg-slate-700 text-white';
    case 'checked_in':  return 'bg-brand-700 text-white';
    case 'checked_out': return 'bg-badge-success text-status-success';
    case 'cancelled':   return 'bg-badge-error text-status-error';
    case 'no_show':     return 'bg-badge-warning text-status-warning';
  }
}
export function resStatusLabel(status: ReservationStatus): string {
  switch (status) {
    case 'requested':   return 'À confirmer';
    case 'declined':    return 'Refusée';
    case 'confirmed':   return 'Confirmée';
    case 'checked_in':  return 'En cours';
    case 'checked_out': return 'Parti';
    case 'cancelled':   return 'Annulée';
    case 'no_show':     return 'No-show';
  }
}

/** Statut affiché : une demande dont le jour d'arrivée est passé n'attend plus de réponse */
export function reservationLabel(res: HotelReservation): string {
  return isRequestExpired(res, todayStr()) ? 'Sans réponse' : resStatusLabel(res.status);
}
export function reservationStyle(res: HotelReservation): string {
  return isRequestExpired(res, todayStr()) ? 'bg-surface-input text-content-secondary' : resStatusStyle(res.status);
}

/** Message WhatsApp qui donne au client la réponse de l'hôtel à sa demande en ligne */
export function answerMessage(res: HotelReservation, hotelName: string, currency: string): string {
  const name  = res.guest?.full_name?.trim();
  const hello = name ? `Bonjour ${name},` : 'Bonjour,';
  const stay  = `du ${fmt(res.check_in)} au ${fmt(res.check_out)}`;
  if (res.status === 'declined') {
    return `${hello}\n\n${hotelName} ne peut malheureusement pas vous recevoir ${stay}. Répondez à ce message pour chercher une autre date.`;
  }
  const nights = nightsBetween(res.check_in, res.check_out);
  return [
    hello,
    '',
    `Votre réservation à *${hotelName}* est confirmée ✅`,
    `Chambre ${res.room?.number ?? ''} · ${stay} (${nights} nuit${nights > 1 ? 's' : ''})`,
    `Total : ${fmtMoney(res.total, currency)}`,
    ...(res.confirmation_token
      ? ['', `Détails : ${getPublicSiteUrl()}/reservation/${res.business_id}/confirmation/${res.confirmation_token}`]
      : []),
  ].join('\n');
}

export function sourceLabel(source?: string | null): string {
  if (!source || source === 'direct') return 'Direct';
  if (source === 'public') return 'En ligne';
  return source;
}

export function sourceBadgeStyle(source?: string | null): string {
  if (source === 'public') return 'bg-badge-brand text-content-brand border border-brand-700';
  return 'bg-surface-input text-content-secondary border border-surface-border';
}
