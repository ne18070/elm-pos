import { supabase } from './client';

/**
 * Résumé du matin des boutiques (migration 260) : réglage par compte ET par
 * établissement, le même que l'écran Notifications de l'espace partenaire de l'app.
 * Réservé au propriétaire / admin / manager (ceux qui reçoivent le résumé).
 */

/** Fonction absente (migration 260 pas encore appliquée) */
function isMissingFunction(error: { code?: string } | null): boolean {
  return error?.code === 'PGRST202' || error?.code === '42883';
}

/** null : réglage indisponible (migration absente) — ne rien afficher */
export async function getMorningSummaryEnabled(businessId: string): Promise<boolean | null> {
  const { data, error } = await supabase.rpc('morning_summary_enabled', { p_business_id: businessId });
  if (isMissingFunction(error)) return null;
  if (error) throw new Error(error.message);
  return data !== false;
}

/** Renvoie l'état enregistré */
export async function setMorningSummary(businessId: string, enabled: boolean): Promise<boolean> {
  const { data, error } = await supabase.rpc('set_morning_summary', { p_business_id: businessId, p_enabled: enabled });
  if (error) throw new Error(error.message);
  return data !== false;
}
