import { supabase } from './client';
import { q } from './q';

// eslint-disable-next-line @typescript-eslint/no-explicit-any

export interface Client {
  id: string;
  business_id: string;
  name: string;
  type?: string | null; // ex: personne_morale, association
  identification_number?: string | null; // RCCM, NINEA, CNI
  representative_name?: string | null; // Pour les personnes morales
  phone?: string | null;
  email?: string | null;
  address?: string | null;
  notes?: string | null;
  created_at: string;
}

export type ClientForm = Omit<Client, 'id' | 'business_id' | 'created_at'>;

export async function getClients(businessId: string): Promise<Client[]> {
  const rows = await q<Client[]>(
    supabase.from('clients').select('*').eq('business_id', businessId).order('name'),
  );
  return rows ?? [];
}

export async function createClient(businessId: string, form: ClientForm): Promise<Client> {
  return q<Client>(
    supabase.from('clients').insert({ business_id: businessId, ...form }).select().single(),
  );
}

export async function updateClient(id: string, form: Partial<ClientForm>): Promise<Client> {
  return q<Client>(supabase.from('clients').update(form).eq('id', id).select().single());
}

export async function searchClients(businessId: string, query: string): Promise<Client[]> {
  if (!query.trim()) return [];
  const { data } = await supabase
    .from('clients')
    .select('*')
    .eq('business_id', businessId)
    .or(`name.ilike.%${query.trim()}%,phone.ilike.%${query.trim()}%`)
    .order('name')
    .limit(8);
  return data ?? [];
}

export async function deleteClient(id: string): Promise<void> {
  await q(supabase.from('clients').delete().eq('id', id));
}

/** Même règle que `public.normalize_phone` (SQL) : chiffres seuls, sans 00, +221 pour 9 chiffres en 7/3. */
export function normalizePhone(phone: string | null | undefined): string | null {
  const d = (phone ?? '').replace(/\D/g, '').replace(/^00/, '');
  if (!d) return null;
  return d.length === 9 && /^[37]/.test(d) ? `221${d}` : d;
}

/** Autre client de la liste qui a déjà ce numéro (un numéro = un client, migration 234). */
export function clientWithPhone(clients: Client[], phone: string | null | undefined, exceptId?: string): Client | null {
  const key = normalizePhone(phone);
  if (!key) return null;
  return clients.find((c) => c.id !== exceptId && normalizePhone(c.phone) === key) ?? null;
}
