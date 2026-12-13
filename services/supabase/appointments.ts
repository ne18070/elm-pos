import { supabase } from './client';

/**
 * Demandes de rendez-vous (migration 185) — module Services du dashboard.
 * Le client demande depuis l'app ELM Boutique ; la boutique confirme, propose une
 * autre heure ou refuse (respond_appointment). Chaque réponse notifie le client.
 */

export type AppointmentStatus =
  | 'requested' | 'confirmed' | 'proposed' | 'declined' | 'cancelled' | 'done' | 'no_show';

export type AppointmentSlot = 'morning' | 'afternoon' | 'evening' | 'exact';

export type AppointmentAction = 'confirm' | 'propose' | 'decline' | 'done' | 'no_show';

export interface Appointment {
  id: string;
  business_id: string;
  service_name: string | null;
  client_name: string;
  client_phone: string;
  requested_date: string;   // AAAA-MM-JJ
  requested_slot: AppointmentSlot;
  requested_time: string | null; // HH:MM:SS
  client_note: string | null;
  status: AppointmentStatus;
  scheduled_at: string | null;
  shop_message: string | null;
  created_at: string;
}

export const SLOT_LABELS: Record<AppointmentSlot, string> = {
  morning:   'Matin',
  afternoon: 'Après-midi',
  evening:   'Fin de journée',
  exact:     'Heure précise',
};

/** Heure proposée par défaut pour confirmer un créneau */
export const SLOT_DEFAULT_TIME: Record<AppointmentSlot, string> = {
  morning:   '09:00',
  afternoon: '14:00',
  evening:   '17:30',
  exact:     '09:00',
};

export const STATUS_LABELS: Record<AppointmentStatus, string> = {
  requested: 'À traiter',
  proposed:  'Proposé au client',
  confirmed: 'Confirmé',
  declined:  'Refusé',
  cancelled: 'Annulé par le client',
  done:      'Effectué',
  no_show:   'Client absent',
};

/** Demandes en cours et rendez-vous des 60 derniers jours */
export async function getAppointments(businessId: string): Promise<Appointment[]> {
  const since = new Date(Date.now() - 60 * 86_400_000).toISOString().slice(0, 10);
  const { data, error } = await supabase
    .from('appointments' as never)
    .select('id, business_id, service_name, client_name, client_phone, requested_date, requested_slot, requested_time, client_note, status, scheduled_at, shop_message, created_at')
    .eq('business_id', businessId)
    .or(`status.in.(requested,proposed,confirmed),created_at.gte.${since}`)
    .order('created_at', { ascending: false })
    .limit(300);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as Appointment[];
}

export async function respondAppointment(
  id: string,
  action: AppointmentAction,
  opts: { scheduledAt?: Date; message?: string } = {},
): Promise<void> {
  const { error } = await supabase.rpc('respond_appointment' as never, {
    p_appointment_id: id,
    p_action: action,
    p_scheduled_at: opts.scheduledAt ? opts.scheduledAt.toISOString() : undefined,
    p_message: opts.message?.trim() || undefined,
  } as never);
  if (error) throw new Error(error.message.replace(/^ACCES_REFUSE:\s*/, ''));
}

/** Statut des rendez-vous d'alertes affichées (nettoyage des notifications traitées) */
export async function getAppointmentStatuses(ids: string[]): Promise<Map<string, AppointmentStatus>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await supabase
    .from('appointments' as never)
    .select('id, status')
    .in('id', ids);
  if (error) throw error;
  const rows = (data ?? []) as unknown as { id: string; status: AppointmentStatus }[];
  return new Map(rows.map((r) => [r.id, r.status]));
}
