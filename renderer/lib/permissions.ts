import type { UserRole, Business } from '@pos-types';

// -- Permission Groups --------------------------------------------------------

export type PermissionGroup = 'navigation' | 'finance' | 'gestion' | 'admin';

export interface PermissionMeta {
  label:        string;
  group:        PermissionGroup;
  defaultRoles: readonly UserRole[];
  feature?:     string | readonly string[];
}

// -- Permissions Definition (Source Unique de Vérité) --------------------------

const PERMISSIONS_MAP = {
  // -- Navigation (Pages)
  view_pos:               { label: 'Accès caisse (POS)',           group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['pos', 'retail'] },
  // La caisse sert aussi le module Prestations : on n'y encaisse un ordre de
  // travail qu'avec une session ouverte (PayModal). Sans 'service' ici, un
  // établissement à prestations sans POS (ex. location) ne pouvait jamais encaisser.
  view_cash_session:      { label: 'Accès gestion de caisse',       group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['pos', 'retail', 'service'] },
  view_orders:            { label: 'Accès commandes/ventes',       group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['pos', 'retail'] },
  view_all_orders:        { label: 'Voir toutes les factures (sinon : ses ventes des 30 derniers jours)', group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['pos', 'retail'] },
  view_services:          { label: 'Accès prestations service',    group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'service' },
  view_livraisons:        { label: 'Accès suivi livraisons',       group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['livraison', 'delivery'] },
  // Compte livreur (migration 204) : ses livraisons uniquement (RLS + RPC le limitent aux commandes qui lui sont attribuées)
  view_my_deliveries:     { label: 'Accès « Mes livraisons » (livreur)', group: 'navigation', defaultRoles: ['livreur'] },
  view_livreurs:          { label: 'Accès gestion livreurs',       group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['livraison', 'delivery'] },
  view_clients:           { label: 'Accès base clients',           group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'] }, 
  view_products:          { label: 'Accès catalogue produits',     group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  view_approvisionnement: { label: 'Accès stocks/entrées',         group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['approvisionnement', 'stock'] },
  view_inventaire:        { label: 'Accès inventaire (comptage)',  group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['approvisionnement', 'stock'] },
  view_revendeurs:        { label: 'Accès réseau revendeurs',      group: 'navigation', defaultRoles: ['admin', 'owner'], feature: ['revendeurs'] },
  view_commande_rapide:   { label: 'Accès commande rapide (revendeurs)', group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['revendeurs'] },
  view_hotel:             { label: 'Accès module hôtel',           group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'hotel' },
  view_categories:        { label: 'Accès catégories produits',    group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  view_coupons:           { label: 'Accès coupons/remises',        group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: ['coupons', 'retail'] },
  view_analytics:         { label: 'Accès statistiques (CA)',       group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'] }, 
  view_depenses:          { label: 'Accès suivi dépenses',         group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['expenses', 'comptabilite'] },
  view_comptabilite:      { label: 'Accès états comptables',       group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'comptabilite' },
  view_activity:          { label: 'Accès journal audit',          group: 'admin',      defaultRoles: ['manager', 'admin', 'owner'] }, 
  view_recovery:          { label: 'Accès récupération données',   group: 'admin',      defaultRoles: ['admin', 'owner'] },
  // view_import:            { label: 'Accès import base de données',  group: 'admin',      defaultRoles: ['admin', 'owner'] },
  // Ouvert aux employés (assistants, clercs) : sans cela, un employé de cabinet
  // n'avait accès à rien d'autre que les Réglages. Créer / modifier / archiver
  // restent réservés aux managers par défaut (create_dossier, edit_dossier…).
  view_dossiers:          { label: 'Accès dossiers juridiques',    group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'dossiers' },
  view_honoraires:        { label: 'Accès facturation honoraires', group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'honoraires' },
  view_contrats:          { label: 'Accès contrats location',      group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: 'contrats' },
  view_voitures:          { label: 'Accès vente voitures',         group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'], feature: 'voitures' },
  view_staff:             { label: 'Accès personnel & RH',         group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  view_my_hr:             { label: 'Accès Mon Espace RH (self-service)', group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'staff' },
  view_team_tracking:     { label: 'Accès tracking équipe',        group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'tracking' },
  view_menu_du_jour:           { label: 'Accès menu du jour',             group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'restaurant' },
  view_commandes_emporter:     { label: 'Accès commandes emporter/livraison', group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'restaurant' },
  
  // Éducation
  view_eleves:            { label: 'Accès base élèves',            group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['eleves', 'education'] },
  view_classes:           { label: 'Accès gestion classes',        group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['classes', 'education'] },
  view_scolarite:         { label: 'Accès suivi scolarité',        group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['scolarite', 'education'] },
  view_notes:             { label: 'Accès notes & bulletins',      group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['notes', 'education'] },
  manage_education:       { label: 'Gérer les fiches élèves/classes', group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'education' },
  add_grade:              { label: 'Saisir les notes',             group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'notes' },

  view_whatsapp:          { label: 'Accès support WhatsApp',       group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'whatsapp' },

  // Publicités Meta/TikTok — sans clé `feature` : ouvert à tous les types
  // d'établissement. Lancer une campagne engage une dépense facturée
  // directement par la plateforme, d'où la séparation voir / gérer.
  view_marketing:         { label: 'Accès publicités (Meta/TikTok)', group: 'navigation', defaultRoles: ['manager', 'admin', 'owner'] },
  manage_marketing:       { label: 'Créer et piloter des publicités', group: 'gestion',   defaultRoles: ['admin', 'owner'] },

  view_evenements:        { label: 'Accès gestion événements',     group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'evenements' },
  manage_evenements:      { label: 'Gérer événements & invités',   group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'evenements' },
  view_settings:          { label: 'Accès paramètres',              group: 'admin',      defaultRoles: ['staff', 'manager', 'admin', 'owner'] }, 
  // view_ai_assistant:      { label: 'Acces assistant IA local',       group: 'navigation', defaultRoles: ['staff', 'manager', 'admin', 'owner'] },

  // -- Actions Générales
  manage_cash_session:    { label: 'Ouvrir/Clôturer la caisse',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['pos', 'retail', 'service'] },
  view_financials:        { label: 'Voir marges & bénéfices',      group: 'finance',    defaultRoles: ['admin', 'owner'] },
  manage_team:            { label: 'Gérer l\'équipe (inviter/rôles)', group: 'admin',      defaultRoles: ['admin', 'owner'] },
  manage_settings:        { label: 'Modifier config business',     group: 'admin',      defaultRoles: ['manager', 'admin', 'owner'] },
  cancel_orders:          { label: 'Annuler des commandes/ventes',  group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'retail' },
  edit_orders:            { label: 'Modifier une commande en attente (non encaissée)', group: 'gestion', defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'retail' },
  manage_expenses:        { label: 'Enregistrer des dépenses',     group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'expenses' },
  delete_expense:         { label: 'Supprimer des dépenses',       group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'expenses' },
  delete_data:            { label: 'Supprimer données critiques',   group: 'admin',      defaultRoles: ['admin', 'owner'] },

  // Prestations
  create_service_order:   { label: 'Créer un travail (atelier)',    group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'service' },
  edit_service_order:     { label: 'Modifier un travail (atelier)', group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'service' },
  update_service_status:  { label: 'Changer statut prestations',  group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'service' },
  collect_service_payment:{ label: 'Encaisser les prestations',     group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'service' },
  share_service_order:    { label: 'Partager reçus prestation',    group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'service' },
  cancel_service_order:   { label: 'Annuler un travail (atelier)', group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'service' },
  manage_service_catalog: { label: 'Gérer catalogue prestations', group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'service' },

  // Livraisons
  assign_livreur:         { label: 'Assigner des livreurs',         group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['livraison', 'delivery'] },
  confirm_delivery:       { label: 'Confirmer les livraisons',     group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['livraison', 'delivery'] },
  manage_livreurs:        { label: 'Gérer la liste des livreurs',   group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['livraison', 'delivery'] },

  // CRM
  create_client:          { label: 'Ajouter des clients',           group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'] },
  edit_client:            { label: 'Modifier les clients',          group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'] },
  delete_client:          { label: 'Supprimer des clients',         group: 'admin',      defaultRoles: ['admin', 'owner'] },
  import_clients:         { label: 'Importer des clients (CSV)',    group: 'admin',      defaultRoles: ['admin', 'owner'] },
  export_clients:         { label: 'Exporter la base clients',      group: 'admin',      defaultRoles: ['admin', 'owner'] },

  // Produits
  create_product:         { label: 'Ajouter des produits',          group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  edit_product:           { label: 'Modifier les produits',         group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  delete_product:         { label: 'Supprimer des produits',        group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: ['stock', 'retail'] },
  import_products:        { label: 'Importer des produits (CSV)',   group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: ['stock', 'retail'] },
  export_products:        { label: 'Exporter catalogue produits',  group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: ['stock', 'retail'] },
  print_barcodes:         { label: 'Imprimer des codes-barres',     group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  share_shop:             { label: 'Partager le lien boutique',     group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'retail' },
  manage_inventory:       { label: 'Gérer les stocks (entrées)',    group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['approvisionnement', 'stock'] },
  validate_inventaire:    { label: 'Valider un inventaire (ajuste le stock)', group: 'gestion', defaultRoles: ['manager', 'admin', 'owner'], feature: ['approvisionnement', 'stock'] },
  create_category:        { label: 'Ajouter des catégories',        group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  edit_category:          { label: 'Modifier les catégories',       group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['stock', 'retail'] },
  delete_category:        { label: 'Supprimer des catégories',      group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: ['stock', 'retail'] },
  manage_coupons:         { label: 'Gérer les coupons',            group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['coupons', 'retail'] },

  // Revendeurs
  manage_revendeurs:      { label: 'Gérer les revendeurs',         group: 'gestion',    defaultRoles: ['admin', 'owner'],             feature: ['revendeurs'] },
  manage_reseller_clients: { label: 'Gérer clients revendeurs',     group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['revendeurs'] },
  manage_reseller_offers:  { label: 'Gérer offres revendeurs',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: ['revendeurs'] },
  print_reseller_bl:      { label: 'Imprimer bons de livraison',    group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: ['revendeurs'] },

  // Hôtel
  manage_rooms:           { label: 'Gérer les chambres',           group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'hotel' },
  manage_reservations:    { label: 'Gérer les réservations',       group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'hotel' },
  hotel_checkin:          { label: 'Effectuer les check-in',        group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'hotel' },
  hotel_checkout:         { label: 'Effectuer les check-out',       group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'hotel' },
  hotel_cancel_res:       { label: 'Annuler des réservations',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'hotel' },
  manage_guests:          { label: 'Gérer les clients hôtel',      group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'hotel' },

  // Juridique
  create_dossier:         { label: 'Créer nouveaux dossiers',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'dossiers' },
  edit_dossier:           { label: 'Modifier les dossiers',         group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'dossiers' },
  manage_workflows:       { label: 'Gérer modèles processus',       group: 'gestion',    defaultRoles: ['admin', 'owner'],             feature: 'dossiers' },
  launch_workflow:        { label: 'Lancer un processus',           group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'dossiers' },
  add_fee:                { label: 'Ajouter des honoraires',        group: 'finance',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'honoraires' },
  archive_dossier:        { label: 'Archiver des dossiers',         group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'dossiers' },
  manage_legal_config:    { label: 'Configurer cabinet',           group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'dossiers' },

  // Contrats
  create_contrat:         { label: 'Créer nouveaux contrats',      group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'contrats' },
  edit_contrat:           { label: 'Modifier les contrats',         group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'contrats' },
  manage_vehicles:        { label: 'Gérer flotte véhicules',       group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'contrats' },
  manage_contract_templates: { label: 'Gérer modèles contrat',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'contrats' },
  cancel_contract:        { label: 'Annuler contrat location',     group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'contrats' },

  // Voitures
  create_voiture:         { label: 'Ajouter véhicules (vente)',     group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'voitures' },
  edit_voiture:           { label: 'Modifier véhicules (vente)',    group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'voitures' },
  delete_voiture:         { label: 'Supprimer véhicules (vente)',   group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'voitures' },
  manage_leads:           { label: 'Gérer les prospects (leads)',   group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'voitures' },

  // RH
  manage_staff:           { label: 'Gérer les employés',           group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'staff' },
  manage_staff_attendance: { label: 'Gérer les présences',          group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_documents:  { label: 'Gérer dossier RH (documents, checklist)', group: 'gestion', defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_payroll:    { label: 'Gérer la paie',                group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'staff' },
  manage_staff_tasks:      { label: 'Tâches RH (vue équipe)',       group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_objectives: { label: 'Gérer les objectifs',          group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_trainings: { label: 'Gérer les demandes de formation', group: 'gestion',  defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_missions:  { label: 'Gérer les ordres de mission',   group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'staff' },
  manage_staff_finances:  { label: 'Gérer les prêts et avances',    group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'staff' },
  manage_team_tracking:    { label: 'Suivre équipe sur carte',      group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'tracking' },

  // Menu
  manage_daily_menu:      { label: 'Gérer le menu du jour',        group: 'gestion',    defaultRoles: ['staff', 'manager', 'admin', 'owner'], feature: 'restaurant' },

  // WhatsApp
  reply_whatsapp:         { label: 'Répondre sur WhatsApp',        group: 'gestion',    defaultRoles: ['manager', 'admin', 'owner'], feature: 'whatsapp' },
  manage_whatsapp:        { label: 'Gérer intégration WhatsApp',    group: 'admin',      defaultRoles: ['admin', 'owner'],             feature: 'whatsapp' },
} as const;

export type PermissionKey = keyof typeof PERMISSIONS_MAP;

export const PERMISSIONS: Record<PermissionKey, PermissionMeta> = PERMISSIONS_MAP as any;

export const IMMUTABLE_OWNER_PERMISSIONS: readonly PermissionKey[] = [
  'manage_team',
  'delete_data',
  'view_recovery',
  'view_financials',
];

export const PERMISSION_GROUPS: Record<PermissionGroup, string> = {
  navigation: 'Navigation',
  finance:    'Finance & Stats',
  gestion:    'Gestion',
  admin:      'Administration',
};

// --- Helpers -----------------------------------------------------------------

const ROLE_RANK: Record<UserRole, number> = {
  livreur: -1,
  staff:   0,
  manager: 1,
  admin:   2,
  owner:   3,
};

export function hasRole(userRole: UserRole | undefined | null, minRole: UserRole): boolean {
  return (ROLE_RANK[userRole ?? 'staff'] ?? 0) >= ROLE_RANK[minRole];
}

export function hasFeature(business: Business | null | undefined, feature: string): boolean {
  if (!business) return false;
  const bTypes = business.types ?? [];
  const bFeatures = business.features ?? [];
  
  if (bFeatures.includes(feature)) return true;
  if (bTypes.includes(feature)) return true;
  
  // Héritage strict
  if (feature === 'retail' || feature === 'pos') {
    return bTypes.includes('restaurant') || bTypes.includes('hotel') || bTypes.includes('retail');
  }
  // Les hôtels peuvent activer le module restaurant (bar, room service, menu du jour…)
  if (feature === 'restaurant') {
    return bTypes.includes('hotel');
  }
  if (feature === 'dossiers' || feature === 'honoraires') {
    return bTypes.includes('juridique');
  }
  if (['eleves', 'classes', 'scolarite', 'notes'].includes(feature)) {
    return bTypes.includes('education');
  }
  return false;
}

/**
 * Le module dont dépend cette permission est-il activé pour l'établissement ?
 * (Sans module requis : toujours vrai.) Distingue « module non activé » de
 * « droit refusé par le rôle » — utile pour expliquer une redirection.
 */
export function isPermissionFeatureEnabled(
  permission: PermissionKey,
  business?:  Business | null,
): boolean {
  const meta = PERMISSIONS[permission];
  if (!meta?.feature) return true;
  if (!business) return false;
  const required = Array.isArray(meta.feature) ? meta.feature : [meta.feature];
  return required.some(f => hasFeature(business, f));
}

export function checkPermission(
  role:       UserRole | null | undefined,
  permission: PermissionKey,
  overrides:  Record<string, boolean> = {},
  business?:  Business | null
): boolean {
  const r = role ?? 'staff';
  const meta = PERMISSIONS[permission];
  if (!meta) return false;

  // 1. Strict Feature Check (D'ABORD)
  if (!isPermissionFeatureEnabled(permission, business)) return false;

  // 2. Owners bypass (seulement si feature validée au-dessus)
  if (r === 'owner' && (IMMUTABLE_OWNER_PERMISSIONS as readonly string[]).includes(permission)) {
    return true;
  }

  // 3. Overrides
  if (permission in overrides) {
    return overrides[permission];
  }

  // 4. Role default
  return (meta.defaultRoles as readonly string[]).includes(r);
}

export const ROLE_LABEL: Record<UserRole, string> = {
  owner:   'Propriétaire',
  admin:   'Administrateur',
  manager: 'Manager',
  staff:   'Caissier',
  livreur: 'Livreur',
};

export function getRoleLabel(role: UserRole | undefined | null): string {
  return ROLE_LABEL[role ?? 'staff'] ?? 'Caissier';
}

export function getContextualRoleLabel(role: UserRole | undefined | null, businessType: string | undefined): string {
  const r = role ?? 'staff';
  if (r === 'livreur') return 'Livreur';
  if (businessType === 'juridique') {
    if (r === 'manager') return 'Clerc / Juriste';
    if (r === 'staff') return 'Secrétaire';
  }
  if (businessType === 'restaurant') {
    if (r === 'manager') return 'Maître d\'hôtel';
    if (r === 'staff') return 'Serveur';
  }
  if (businessType === 'hotel') {
    if (r === 'manager') return 'Gouvernant';
    if (r === 'staff') return 'Réceptionniste';
  }
  if (businessType === 'education') {
    if (r === 'manager') return 'Direction';
    if (r === 'staff') return 'Enseignant';
  }
  if (businessType === 'rh') {
    if (r === 'manager') return 'Responsable RH';
    if (r === 'staff') return 'Employé';
  }
  if (businessType === 'service') {
    if (r === 'manager') return 'Responsable';
    if (r === 'staff') return 'Collaborateur';
  }
  return ROLE_LABEL[r] ?? 'Employé';
}

/** Named shortcuts */
export const canViewFinancials = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'view_financials', o, b);
export const canManageSettings = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'manage_settings', o, b);
export const canCancelOrders   = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'cancel_orders', o, b);
export const canManageRooms    = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'manage_rooms', o, b);
export const canManageExpenses = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'manage_expenses', o, b);
export const canManageTeam     = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'manage_team', o, b);
export const canDelete         = (r: UserRole|null|undefined, o?: any, b?: Business|null) => checkPermission(r, 'delete_data', o, b);
