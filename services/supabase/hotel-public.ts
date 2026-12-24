import { supabasePublic as supabase } from './public-client';
import { findPublicBusinessByRef } from './public-business-ref';

// ─── Types ────────────────────────────────────────────────────────────────────

export interface PublicHotelInfo {
  id: string;
  name: string;
  logo_url: string | null;
  currency: string;
  phone: string | null;
  address: string | null;
  hotel_cancellation_policy: string | null;
  hotel_deposit_info: string | null;
}

export interface PublicRoom {
  id: string;
  number: string;
  type: 'simple' | 'double' | 'twin' | 'suite' | 'familiale';
  floor: string | null;
  capacity: number;
  price_per_night: number;
  weekend_price_per_night: number | null;
  description: string | null;
  amenities: string[];
}

export interface CreatePublicReservationInput {
  business_id:  string;
  room_id:      string;
  guest_name:   string;
  guest_phone:  string;
  guest_email?: string;
  check_in:     string;
  check_out:    string;
  num_guests:   number;
  notes?:       string;
  /** Total affiché au client : la base refuse s'il a changé (hint prices_changed) */
  expected_total: number;
  /** Même identifiant au renvoi : jamais deux demandes pour un même envoi */
  request_id:   string;
}

export interface PublicReservationResult {
  id:                 string;
  confirmation_token: string;
  total:              number;
  nights:             number;
}

export interface PublicReservationDetail {
  id:               string;
  status:           string;
  /** Demande restée sans réponse jusqu'après le jour d'arrivée */
  expired?:         boolean;
  check_in:         string;
  check_out:        string;
  num_guests:       number;
  price_per_night:  number;
  total_room:       number;
  total:            number;
  paid_amount:      number;
  notes:            string | null;
  created_at:       string;
  guest_name:       string;
  guest_phone:      string | null;
  guest_email:      string | null;
  room_number:      string;
  room_type:        string;
  room_floor:       string | null;
  room_capacity:    number;
  room_amenities:   string[];
  business_name:    string;
  business_phone:   string | null;
  logo_url:         string | null;
  currency:         string;
  deposit_info?:    string | null;
  cancellation_policy?: string | null;
}

// ─── Fonctions publiques ──────────────────────────────────────────────────────

export async function getPublicHotelInfo(businessId: string): Promise<PublicHotelInfo | null> {
  return findPublicBusinessByRef<PublicHotelInfo>(
    businessId,
    'id, name, logo_url, currency, phone, address, hotel_cancellation_policy, hotel_deposit_info',
  );
}

export async function getAvailableRooms(
  businessId: string,
  checkIn:    string,
  checkOut:   string,
): Promise<PublicRoom[]> {
  const { data, error } = await supabase.rpc('get_available_rooms', {
    p_business_id: businessId,
    p_check_in:    checkIn,
    p_check_out:   checkOut,
  });
  if (error) throw new Error(error.message);
  return (data ?? []) as PublicRoom[];
}

export async function createPublicReservation(
  input: CreatePublicReservationInput,
): Promise<PublicReservationResult> {
  const { data, error } = await supabase.rpc('create_public_reservation', {
    p_data: {
      business_id:  input.business_id,
      room_id:      input.room_id,
      guest_name:   input.guest_name,
      guest_phone:  input.guest_phone,
      guest_email:  input.guest_email ?? '',
      check_in:     input.check_in,
      check_out:    input.check_out,
      num_guests:   input.num_guests,
      notes:        input.notes ?? '',
      expected_total: input.expected_total,
      request_id:   input.request_id,
    },
  });
  if (error) throw Object.assign(new Error(error.message), { hint: error.hint });
  return data as PublicReservationResult;
}

/** null = lien inconnu ; une coupure réseau lève une erreur (ne jamais dire « introuvable ») */
export async function getPublicReservation(
  token: string,
): Promise<PublicReservationDetail | null> {
  const { data, error } = await supabase.rpc('get_public_reservation', {
    p_token: token,
  });
  if (error) throw new Error(error.message);
  return (data ?? null) as PublicReservationDetail | null;
}
