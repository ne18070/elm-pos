import { parseOpeningHours, type OpeningHours } from '../../domain/opening-hours';
import { adminRequest } from './admin-api';
import type { DeliveryZone } from './boutique';
import { supabase } from './client';
import type { TablesInsert } from './database.types';
import type { Business, Organization, UserRole, BusinessType } from '../../types';

export interface BusinessMembership {
  business: Business;
  role: UserRole;
}

export interface BusinessMember {
  user_id: string;
  full_name: string;
  email: string;
  avatar_url?: string;
  role: UserRole;
  joined_at: string;
}

export interface OrganizationWithBusinesses extends Organization {
  owner_name?: string;
  owner_email?: string;
  businesses: Business[];
}

// --- Organizations ------------------------------------------------------------

export async function getOrganization(orgId: string): Promise<Organization> {
  const { data, error } = await supabase
    .from('organizations').select('*').eq('id', orgId).single();
  if (error) throw new Error(error.message);
  return data as Organization;
}

/** Toutes les organizations (superadmin) avec leurs établissements */
export async function getAllOrganizationsAdmin(): Promise<OrganizationWithBusinesses[]> {
  const { data, error } = await supabase
    .rpc('get_all_organizations_admin');
  if (error) throw new Error(error.message);

  return ((data as any[]) ?? []).map((row: any) => ({
    id:           row.id,
    legal_name:   row.legal_name,
    denomination: row.denomination,
    rib:          row.rib,
    owner_id:     row.owner_id,
    owner_name:   row.owner_name ?? undefined,
    owner_email:  row.owner_email ?? undefined,
    currency:     row.currency,
    country:      row.country,
    created_at:   row.created_at,
    businesses:   (row.businesses ?? []) as Business[],
  }));
}

/** Établissements sans organization (superadmin) */
export async function getUnassignedBusinesses(): Promise<Business[]> {
  const { data, error } = await supabase
    .from('businesses')
    .select('*')
    .is('organization_id', null)
    .order('created_at', { ascending: false });
  if (error) throw new Error(error.message);
  return data as Business[];
}

/**
 * Superadmin. Supprime une organisation sans propriétaire (et ses établissements)
 * ou un établissement orphelin. Aucun compte utilisateur n'est supprimé.
 */
export async function deleteStructureAdmin(target: { organizationId: string } | { businessId: string }): Promise<void> {
  await adminRequest('/api/admin/delete-structure', { body: target, fallback: 'Erreur lors de la suppression' });
}

/** Créer une organization depuis le backoffice superadmin */
export async function createOrganizationAdmin(data: {
  legal_name: string;
  denomination?: string;
  rib?: string;
  currency?: string;
  country?: string;
}): Promise<Organization> {
  const { data: result, error } = await supabase
    .from('organizations')
    .insert({
      legal_name:   data.legal_name,
      denomination: data.denomination || null,
      rib:          data.rib || null,
      currency:     data.currency || 'XOF',
      country:      data.country || null,
    })
    .select()
    .single();
  if (error) throw new Error(error.message);
  return result as Organization;
}

/** Mettre à jour une organization */
export async function updateOrganization(
  orgId: string,
  // null = vider le champ
  patch: Partial<Omit<Organization, 'denomination' | 'rib'>> & { denomination?: string | null; rib?: string | null }
): Promise<void> {
  const { error } = await supabase
    .from('organizations')
    .update(patch)
    .eq('id', orgId);
  if (error) throw new Error(error.message);
}

// --- Blocage d'organisation (superadmin, migration 166) ----------------------

export interface OrganizationBlock {
  organization_id: string;
  reason: string | null;
  created_at: string;
}

/** Organisations bloquées (superadmin : toutes ; membre : la sienne) */
export async function getOrganizationBlocks(): Promise<OrganizationBlock[]> {
  const { data, error } = await supabase
    .from('organization_blocks')
    .select('organization_id, reason, created_at');
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Organisation de chaque établissement (superadmin) — établissements sans organisation absents */
export async function getBusinessOrganizationIds(businessIds: string[]): Promise<Map<string, string>> {
  if (businessIds.length === 0) return new Map();
  const { data, error } = await supabase
    .from('businesses')
    .select('id, organization_id')
    .in('id', businessIds)
    .not('organization_id', 'is', null);
  if (error) throw new Error(error.message);
  return new Map((data ?? []).map((b) => [b.id, b.organization_id as string]));
}

/** L'établissement appartient-il à une organisation bloquée ? */
export async function isBusinessBlocked(businessId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc('is_business_blocked', { p_business_id: businessId });
  if (error) throw new Error(error.message);
  return !!data;
}

/**
 * Bloque ou débloque une organisation (backoffice). Aucune donnée n'est modifiée :
 * les comptes des membres sont bannis / rétablis et les nouvelles commandes refusées.
 */
export async function setOrganizationBlocked(
  organizationId: string,
  blocked: boolean,
  reason?: string,
): Promise<{ banned: number; restored: number }> {
  const { banned = 0, restored = 0 } = await adminRequest<{ banned?: number; restored?: number }>(
    '/api/admin/organization-block',
    { body: { organizationId, blocked, reason }, fallback: 'Erreur lors du blocage' },
  );
  return { banned, restored };
}

/** Créer un business standalone depuis le backoffice et l'associer à une org */
export async function createOrganization(data: {
  name: string;
  type: BusinessType;
  denomination?: string;
  rib?: string;
  currency?: string;
  tax_rate?: number;
  address?: string;
  phone?: string;
  email?: string;
}): Promise<Business> {
  let features: string[] = [];
  if (data.type === 'retail')      features = ['retail', 'stock', 'expenses'];
  else if (data.type === 'restaurant') features = ['restaurant', 'retail', 'stock', 'expenses'];
  else if (data.type === 'hotel')  features = ['hotel', 'retail', 'expenses'];
  else if (data.type === 'service') features = ['legal', 'expenses'];
  else if (data.type === 'rh')     features = ['staff'];

  const { data: result, error } = await supabase
    .from('businesses')
    .insert({
      ...data,
      currency: data.currency || 'XOF',
      tax_rate: data.tax_rate || 0,
      features,
      types: [data.type],
    } as unknown as TablesInsert<'businesses'>)
    .select()
    .single();

  if (error) throw new Error(error.message);
  return result as unknown as Business;
}

// --- Multi-établissements -----------------------------------------------------

/** Tous les établissements auxquels l'utilisateur connecté appartient */
export async function getMyBusinesses(): Promise<BusinessMembership[]> {
  const { data, error } = await supabase.rpc('get_my_businesses');
  if (error) throw new Error(error.message);

  return (data as unknown as any[]).map((row) => ({
    business: {
      id:                row.id,
      name:              row.name,
      public_slug:       row.public_slug,
      type:              row.type,
      denomination:      row.denomination,
      rib:               row.rib,
      brand_config:      row.brand_config,
      types:             row.types    ?? [],
      features:          row.features ?? [],
      industry_sector:   row.industry_sector ?? null,
      onboarding_done:   row.onboarding_done  ?? false,
      address:           row.address,
      phone:             row.phone,
      email:             row.email,
      logo_url:          row.logo_url,
      currency:          row.currency,
      tax_rate:          row.tax_rate,
      tax_inclusive:     row.tax_inclusive ?? false,
      receipt_footer:    row.receipt_footer,
      stock_units:       row.stock_units,
      webhook_whitelist: row.webhook_whitelist,
      owner_id:          row.owner_id,
      organization_id:   row.organization_id   ?? null,
      organization_name: row.organization_name ?? null,
      created_at:        row.created_at,
    } as Business,
    role: row.member_role,
  }));
}

/** Mettre à jour les informations d'un établissement */
export async function updateBusiness(
  businessId: string,
  patch: Partial<Business>
): Promise<void> {
  const { data, error } = await supabase
    .from('businesses')
    .update(patch as unknown as TablesInsert<'businesses'>)
    .eq('id', businessId)
    .select('id');
  if (error) throw new Error(error.message);
  // RLS peut laisser passer un UPDATE qui ne matche 0 ligne sans lever
  // d'erreur (PostgREST renvoie alors un tableau vide) — sans ce contrôle,
  // l'appelant croit la sauvegarde réussie alors que rien n'a été persisté.
  if (!data || data.length === 0) {
    throw new Error('Aucune ligne mise à jour — vérifiez vos droits sur cet établissement');
  }
}

/**
 * Enregistre seulement les options [patch] de brand_config, fusionnées dans la base
 * (merge_brand_config, migration 249) : une option changée ailleurs entre-temps n'est
 * pas écrasée par la copie du navigateur. Ne jamais envoyer brand_config entier par
 * updateBusiness. Renvoie le brand_config complet, à jour.
 */
export async function mergeBrandConfig(
  businessId: string,
  patch: Record<string, unknown>,
): Promise<Record<string, any>> {
  const { data, error } = await supabase.rpc('merge_brand_config' as never, {
    p_business_id: businessId,
    p_patch:       patch,
  } as never);
  if (error) throw new Error((error as { message?: string }).message ?? 'Enregistrement impossible');
  return (data ?? {}) as Record<string, any>;
}

/** Visibilité dans l'annuaire de l'app ELM Boutique (true par défaut, migration 156) */
export async function getDirectoryListed(businessId: string): Promise<boolean> {
  const { data, error } = await supabase
    .from('businesses')
    .select('directory_listed')
    .eq('id', businessId)
    .maybeSingle();
  if (error) throw new Error(error.message);
  return data?.directory_listed ?? true;
}

export async function setDirectoryListed(businessId: string, listed: boolean): Promise<void> {
  await updateBusiness(businessId, { directory_listed: listed });
}

/** Longueur max de businesses.description (contrainte de la migration 181) */
export const BUSINESS_DESCRIPTION_MAX = 500;

/**
 * Description affichée sur la vitrine publique et dans l'app (migration 181).
 * `undefined` = colonne absente (migration pas encore appliquée) : le champ est caché.
 * Lue à part : get_my_businesses (store auth) ne la renvoie pas.
 */
export async function getBusinessDescription(businessId: string): Promise<string | null | undefined> {
  const { data, error } = await supabase
    .from('businesses')
    .select('description')
    .eq('id', businessId)
    .maybeSingle();
  if (error) {
    if (/column .* does not exist/i.test(error.message) || error.code === '42703') return undefined;
    throw new Error(error.message);
  }
  return (data as { description?: string | null } | null)?.description ?? null;
}

export async function setBusinessDescription(businessId: string, description: string): Promise<void> {
  const value = description.trim();
  await updateBusiness(businessId, { description: value || null } as unknown as Partial<Business>);
}

export interface DeliveryFeeSettings {
  /** null = pas de livraison, retrait seulement (migration 244), 0 = livraison gratuite */
  delivery_fee: number | null;
  /** Livraison gratuite à partir de ce sous-total */
  delivery_free_from: number | null;
}

/** Frais de livraison (migration 212) ; `undefined` = colonnes absentes, champs cachés. */
export async function getDeliveryFees(businessId: string): Promise<DeliveryFeeSettings | undefined> {
  const { data, error } = await supabase
    .from('businesses')
    .select('delivery_fee, delivery_free_from')
    .eq('id', businessId)
    .maybeSingle();
  if (error) {
    if (/column .* does not exist/i.test(error.message) || error.code === '42703') return undefined;
    throw new Error(error.message);
  }
  return { delivery_fee: data?.delivery_fee ?? null, delivery_free_from: data?.delivery_free_from ?? null };
}

export async function setDeliveryFees(businessId: string, fees: DeliveryFeeSettings): Promise<void> {
  await updateBusiness(businessId, fees as unknown as Partial<Business>);
}

/** Frais par distance (migration 216), [] = montant unique ; `undefined` = colonne absente. */
export async function getDeliveryZones(businessId: string): Promise<DeliveryZone[] | undefined> {
  const { data, error } = await supabase
    .from('businesses')
    .select('delivery_zones')
    .eq('id', businessId)
    .maybeSingle();
  if (error) {
    if (/column .* does not exist/i.test(error.message) || error.code === '42703') return undefined;
    throw new Error(error.message);
  }
  return (data?.delivery_zones ?? []) as unknown as DeliveryZone[];
}

export async function setDeliveryZones(businessId: string, zones: DeliveryZone[]): Promise<void> {
  await updateBusiness(businessId, { delivery_zones: zones.length ? zones : null } as unknown as Partial<Business>);
}

/** Horaires (migration 264), null = non indiqués ; `undefined` = colonne absente. */
export async function getOpeningHours(businessId: string): Promise<OpeningHours | null | undefined> {
  const { data, error } = await supabase
    .from('businesses')
    .select('opening_hours')
    .eq('id', businessId)
    .maybeSingle();
  if (error) {
    if (/column .* does not exist/i.test(error.message) || error.code === '42703') return undefined;
    throw new Error(error.message);
  }
  return parseOpeningHours(data?.opening_hours);
}

export async function setOpeningHours(businessId: string, hours: OpeningHours | null): Promise<void> {
  await updateBusiness(businessId, { opening_hours: hours } as unknown as Partial<Business>);
}

export interface BusinessLocation { latitude: number; longitude: number }

/** Position sur la carte (migration 214), null = pas indiquée ; `undefined` = colonnes absentes. */
export async function getBusinessLocation(businessId: string): Promise<BusinessLocation | null | undefined> {
  const { data, error } = await supabase
    .from('businesses')
    .select('latitude, longitude')
    .eq('id', businessId)
    .maybeSingle();
  if (error) {
    if (/column .* does not exist/i.test(error.message) || error.code === '42703') return undefined;
    throw new Error(error.message);
  }
  return data?.latitude != null && data.longitude != null
    ? { latitude: data.latitude, longitude: data.longitude } : null;
}

export async function setBusinessLocation(businessId: string, location: BusinessLocation | null): Promise<void> {
  await updateBusiness(businessId, {
    latitude: location?.latitude ?? null, longitude: location?.longitude ?? null,
  } as unknown as Partial<Business>);
}

/**
 * Établissement actif de CET appareil (session Supabase, migration 259) : suivi par
 * la RLS sans en-tête — le Realtime — et par les policies, sans toucher au profil du
 * compte, donc sans changer la boutique des autres postes (caisse, autre navigateur,
 * app partenaire). Refusé si le compte n'est pas membre.
 *
 * Serveur sans la migration 259 : bascule du profil (switch_business), l'ancien
 * comportement ; [profileBusinessId] évite alors une bascule inutile quand le profil
 * désigne déjà cette boutique.
 */
export async function switchBusiness(
  businessId: string,
  opts: { profileBusinessId?: string | null } = {},
): Promise<void> {
  const { error } = await supabase.rpc('set_active_business', { p_business_id: businessId });
  if (!error) return;
  if (error.code !== 'PGRST202') throw new Error(error.message);
  if (opts.profileBusinessId === businessId) return;
  const { error: switchError } = await supabase.rpc('switch_business', {
    p_business_id: businessId,
  });
  if (switchError) throw new Error(switchError.message);
}

/** Le profil (users) tel que l'appli l'utilise : rôle et établissement de la boutique affichée. */
export function withActiveMembership<T extends { business_id?: string | null; role?: string | null }>(
  profile: T,
  membership: BusinessMembership,
): T {
  return { ...profile, business_id: membership.business.id, role: membership.role };
}

/**
 * Premier établissement d'un compte (onboarding) : création, essai gratuit d'un mois
 * et onboarding_done (email de bienvenue) en UNE transaction (migration 256) — une
 * coupure ne laisse jamais un établissement sans essai. [requestId], gardé jusqu'au
 * succès, renvoie l'établissement déjà créé quand la réponse s'est perdue.
 *
 * Serveur sans la migration 256 : l'ancien enchaînement des trois appels.
 * Renvoie l'id de l'établissement.
 */
export async function createBusinessWithTrial(
  name: string,
  sector: string,
  requestId: string | undefined,
): Promise<string> {
  const { data, error } = await supabase.rpc('create_business_with_trial', {
    p_name: name,
    p_sector: sector,
    p_request_id: requestId,
  });
  if (!error) return data as string;
  if (error.code !== 'PGRST202') throw error;

  const { data: bizId, error: bizError } = await supabase.rpc('create_business_v2', {
    p_name: name, p_sector: sector,
  });
  if (bizError) throw bizError;
  // Erreurs ignorées comme avant : l'établissement existe, un nouvel essai en créerait
  // un second (pas d'identifiant de requête sans la migration 256)
  await supabase.rpc('activate_trial_v2', { p_biz_id: bizId });
  await supabase.from('businesses').update({ onboarding_done: true }).eq('id', bizId);
  return bizId as string;
}

/** Créer un nouvel établissement rattaché à l'org du propriétaire */
export async function createBusiness(data: {
  name: string;
  denomination?: string;
  type: string;
  currency: string;
  tax_rate: number;
}): Promise<Business> {
  const { data: result, error } = await supabase.rpc('create_business', {
    business_data: data,
  });
  if (error) throw new Error(error.message);
  return result as unknown as Business;
}

// --- Gestion des membres ------------------------------------------------------

export async function getBusiness(businessId: string): Promise<Business> {
  const { data, error } = await supabase
    .from('businesses').select('*').eq('id', businessId).single();
  if (error) throw new Error(error.message);
  return data as unknown as Business;
}

export async function getBusinessMembers(businessId: string): Promise<BusinessMember[]> {
  const { data, error } = await supabase.rpc('get_business_members', {
    p_business_id: businessId,
  });
  if (error) throw new Error(error.message);
  return data as unknown as BusinessMember[];
}

export async function setMemberRole(
  businessId: string,
  userId: string,
  role: UserRole
): Promise<void> {
  const { error } = await supabase.rpc('set_member_role', {
    p_business_id: businessId,
    p_user_id:     userId,
    p_role:        role,
  });
  if (error) throw new Error(error.message);
}

export async function removeBusinessMember(
  businessId: string,
  userId: string
): Promise<void> {
  const { error } = await supabase.rpc('remove_business_member', {
    p_business_id: businessId,
    p_user_id:     userId,
  });
  if (error) throw new Error(error.message);
}

// --- Logo & Assets -----------------------------------------------------------

export async function uploadBusinessLogo(businessId: string, file: File): Promise<string> {
  const ext  = file.name.split('.').pop() ?? 'png';
  const path = `${businessId}/logo.${ext}`;
  
  const { error: upErr } = await supabase.storage
    .from('business-logos')
    .upload(path, file, { upsert: true, contentType: file.type });
    
  if (upErr) throw new Error(upErr.message);
  
  const { data: urlData } = supabase.storage
    .from('business-logos')
    .getPublicUrl(path);
    
  const url = `${urlData.publicUrl}?t=${Date.now()}`; // Cache busting
  
  await updateBusiness(businessId, { logo_url: url });
  return url;
}

export async function deleteBusinessLogo(businessId: string): Promise<void> {
  // null et non undefined : supabase-js retire les clés undefined du JSON,
  // la suppression n'était donc jamais enregistrée en base.
  await updateBusiness(businessId, { logo_url: null as unknown as string });
}

/** @deprecated - utiliser getAllOrganizationsAdmin() pour le backoffice */
export async function getAllOrganizations(): Promise<Business[]> {
  const { data, error } = await supabase
    .from('businesses')
    .select('*')
    .order('created_at', { ascending: false });
  if (error) throw new Error(error.message);
  return data as Business[];
}
