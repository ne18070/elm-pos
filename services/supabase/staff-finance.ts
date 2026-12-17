import { supabase } from './client';
import type { TablesInsert, TablesUpdate } from './database.types';

export type FinancialRequestKind   = 'pret' | 'avance_salaire';
export type FinancialRequestStatus = 'en_attente' | 'approuvee' | 'rejetee' | 'decaissee' | 'remboursee';

export interface StaffFinancialRequest {
  id:               string;
  business_id:      string;
  staff_id:         string;
  kind:             FinancialRequestKind;
  amount:           number;
  reason:           string | null;
  repayment_months: number | null;
  status:           FinancialRequestStatus;
  admin_notes:      string | null;
  approved_at:      string | null;
  approved_by:      string | null;
  created_at:       string;
  updated_at:       string;
  staff?:           { name: string; position: string | null } | null;
}

export const FINANCIAL_REQUEST_KIND_LABELS: Record<FinancialRequestKind, string> = {
  pret:           'Prêt',
  avance_salaire: 'Avance sur salaire',
};

export const FINANCIAL_REQUEST_STATUS_LABELS: Record<FinancialRequestStatus, string> = {
  en_attente: 'En attente',
  approuvee:  'Approuvée',
  rejetee:    'Rejetée',
  decaissee:  'Décaissée',
  remboursee: 'Remboursée',
};

export async function getFinancialRequests(
  businessId: string,
  options?: { staffId?: string; kind?: FinancialRequestKind },
): Promise<StaffFinancialRequest[]> {
  let query = supabase
    .from('staff_financial_requests')
    .select('*, staff(name, position)')
    .eq('business_id', businessId)
    .order('created_at', { ascending: false });
  if (options?.staffId) query = query.eq('staff_id', options.staffId);
  if (options?.kind) query = query.eq('kind', options.kind);

  const { data, error } = await query;
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as StaffFinancialRequest[];
}

export async function createFinancialRequest(input: {
  business_id: string;
  staff_id:    string;
  kind:        FinancialRequestKind;
  amount:      number;
  reason?:     string | null;
  repayment_months?: number | null;
}): Promise<StaffFinancialRequest> {
  const { data, error } = await supabase
    .from('staff_financial_requests')
    .insert(input as unknown as TablesInsert<'staff_financial_requests'>)
    .select()
    .single();
  if (error) throw new Error(error.message);
  return data as unknown as StaffFinancialRequest;
}

/** La demande n'a plus le statut affiché (traitée sur un autre poste) : rien n'est enregistré. */
export class FinancialRequestChangedError extends Error {}

/**
 * Change le statut d'une demande SEULEMENT si elle a encore le statut [seenStatus]
 * montré à l'écran : un autre admin qui l'a refusée, approuvée ou décaissée
 * entre-temps n'est pas écrasé. Approbation (date, auteur) : posée en passant à
 * « approuvée », effacée en revenant à « en attente » / « rejetée », gardée sinon
 * (« décaissée », « remboursée » suivent une approbation).
 */
export async function updateFinancialRequestStatus(
  id: string,
  status: FinancialRequestStatus,
  seenStatus: FinancialRequestStatus,
  adminId?: string,
  adminNotes?: string | null,
): Promise<void> {
  const patch: Record<string, unknown> = { status };
  if (adminNotes !== undefined) patch.admin_notes = adminNotes;
  if (status === 'approuvee') {
    patch.approved_at = new Date().toISOString();
    patch.approved_by = adminId ?? null;
  } else if (status === 'en_attente' || status === 'rejetee') {
    patch.approved_at = null;
    patch.approved_by = null;
  }
  const { data, error } = await supabase
    .from('staff_financial_requests')
    .update(patch as unknown as TablesUpdate<'staff_financial_requests'>)
    .eq('id', id)
    .eq('status', seenStatus)
    .select('id');
  if (error) throw new Error(error.message);
  if (!data || data.length === 0) {
    throw new FinancialRequestChangedError(
      'Cette demande vient d’être traitée par quelqu’un d’autre (ou n’existe plus). La liste a été rechargée.',
    );
  }
}

export async function deleteFinancialRequest(id: string): Promise<void> {
  const { error } = await supabase.from('staff_financial_requests').delete().eq('id', id);
  if (error) throw new Error(error.message);
}
