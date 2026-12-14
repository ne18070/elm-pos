import { supabase } from './client';

// Utilisateurs de l'app ELM Boutique vus du backoffice (migration 210).
// client_accounts n'a aucune policy : lecture par RPC réservées au superadmin.

export interface AppStats {
  clients:    number;
  verified:   number;
  new_7d:     number;
  active_30d: number;
  reachable:  number;
  partners:   number;
}

export interface AppClientRow {
  id:             string;
  display_name:   string;
  declared_phone: string;
  created_at:     string;
  /** Numéro prouvé par SMS / WhatsApp */
  verified:       boolean;
  /** A accepté les offres et nouveautés */
  news:           boolean;
  last_seen_at:   string | null;
  devices:        number;
  platforms:      string[] | null;
  /** Au moins un téléphone peut recevoir une notification */
  reachable:      boolean;
  shops:          number;
}

export interface AppClientDetail {
  id:                    string;
  display_name:          string;
  declared_phone:        string;
  created_at:            string;
  phone_verified_at:     string | null;
  news:                  boolean;
  has_recovery_code:     boolean;
  passkeys:              number;
  /** Compte récupéré par SMS : sous surveillance jusqu'à cette date */
  watch_until:           string | null;
  sms_blocked_until:     string | null;
  recovery_available_at: string | null;
  devices: { id: string; platform: string | null; created_at: string; last_seen_at: string; reachable: boolean }[];
  shops:   { business_id: string; name: string; phone: string; created_at: string; unlinked_at: string | null }[];
}

export interface AppPartnerRow {
  user_id:        string;
  full_name:      string | null;
  email:          string;
  business_id:    string;
  business_name:  string;
  business_phone: string | null;
  /** null : n'est plus dans l'équipe */
  role:           string | null;
  devices:        number;
  last_seen_at:   string;
  platforms:      string[];
}

export type AppClientFilter = 'all' | 'verified' | 'unverified' | 'unreachable';

export interface Page<T> { total: number; rows: T[] }

export const APP_USERS_PAGE_SIZE = 25;

export async function getAppStats(): Promise<AppStats> {
  const { data, error } = await supabase.rpc('admin_app_stats');
  if (error) throw new Error(error.message);
  return data as unknown as AppStats;
}

export async function listAppClients(query: string, filter: AppClientFilter, page: number): Promise<Page<AppClientRow>> {
  const { data, error } = await supabase.rpc('admin_app_clients', {
    p_query:  query.trim() || undefined,
    p_filter: filter,
    p_limit:  APP_USERS_PAGE_SIZE,
    p_offset: page * APP_USERS_PAGE_SIZE,
  });
  if (error) throw new Error(error.message);
  return data as unknown as Page<AppClientRow>;
}

export async function getAppClient(accountId: string): Promise<AppClientDetail | null> {
  const { data, error } = await supabase.rpc('admin_app_client', { p_account_id: accountId });
  if (error) throw new Error(error.message);
  return data as unknown as AppClientDetail | null;
}

export async function listAppPartners(query: string, page: number): Promise<Page<AppPartnerRow>> {
  const { data, error } = await supabase.rpc('admin_app_partners', {
    p_query:  query.trim() || undefined,
    p_limit:  APP_USERS_PAGE_SIZE,
    p_offset: page * APP_USERS_PAGE_SIZE,
  });
  if (error) throw new Error(error.message);
  return data as unknown as Page<AppPartnerRow>;
}
