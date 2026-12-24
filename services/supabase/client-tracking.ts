import { supabase } from './client';

/**
 * Jeton de suivi à partager au client (WhatsApp, SMS). [clientPhone] ne sert
 * qu'aux dossiers : pour un OT, la base prend le numéro de l'ordre lui-même.
 */
export async function getOrCreateTrackingToken(
  _businessId: string,
  entityId: string,
  type: 'service_order' | 'dossier',
  clientPhone?: string | null
): Promise<string> {
  // OT : jeton créé/réutilisé en base sous verrou (pas de doublon), et marqué
  // comme envoyé au client (« Lien partagé ») même s'il avait été créé
  // automatiquement pour son app liée (migration 178)
  if (type === 'service_order') {
    const { data, error } = await supabase.rpc('share_service_order_tracking_token', {
      p_service_order_id: entityId,
    });
    if (error || !data) throw new Error(error?.message ?? 'Lien de suivi indisponible');
    return data;
  }

  // 1. Chercher un token existant valide (le plus récent : il peut y en avoir plusieurs)
  const { data: existing } = await supabase
    .from('client_tracking_tokens')
    .select('token')
    .eq('dossier_id', entityId)
    .gt('expires_at', new Date().toISOString())
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle();

  if (existing) return existing.token;

  // 2. Créer un nouveau token (expire dans 30 jours)
  const token = crypto.randomUUID().replace(/-/g, '');
  const expiresAt = new Date();
  expiresAt.setDate(expiresAt.getDate() + 30);

  const { error } = await supabase
    .from('client_tracking_tokens')
    .insert({
      dossier_id:   entityId,
      token,
      client_phone: clientPhone || null,
      expires_at:   expiresAt.toISOString(),
    } as unknown as import('./database.types').TablesInsert<'client_tracking_tokens'>);

  if (error) throw new Error(error.message);
  return token;
}
