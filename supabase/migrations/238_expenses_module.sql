-- ============================================================================
-- Migration 238 : module « Dépenses » (expenses) dans la liste des modules
--
-- Le module expenses est donné à la création d'une boutique (001, 038, 187) et
-- il est exigé pour enregistrer ou supprimer une dépense (manage_expenses,
-- delete_expense — renderer/lib/permissions.ts, record_expense / delete_expense
-- de la 236). Mais il manquait dans app_modules : invisible dans « Configurer »
-- et dans le backoffice, impossible à activer à la main, et perdu sans bruit quand
-- le backoffice remet les modules par défaut d'un type (business_type_modules).
--
-- 1. expenses dans app_modules, à côté de la Comptabilité.
-- 2. Module par défaut de tous les types d'activité, comme à la création.
--
-- Les boutiques existantes ne sont pas modifiées : celles qui ne l'ont pas le
-- reçoivent par le backoffice (modules de la boutique) ; « Configurer » ne montre
-- que les modules déjà accordés, le propriétaire peut ensuite l'y désactiver.
--
-- À appliquer APRÈS la 237. Rejouable.
-- ============================================================================

INSERT INTO public.app_modules (id, label, description, icon, is_core, is_active, sort_order)
VALUES ('expenses', 'Dépenses', 'Loyer, salaires, factures : enregistrer et suivre les dépenses', 'TrendingDown', false, true, 7)
ON CONFLICT (id) DO UPDATE SET
  label       = EXCLUDED.label,
  description = EXCLUDED.description,
  icon        = EXCLUDED.icon,
  is_active   = true,
  sort_order  = EXCLUDED.sort_order;

INSERT INTO public.business_type_modules (business_type_id, module_id, is_default)
SELECT t.id, 'expenses', true
  FROM public.business_types t
ON CONFLICT (business_type_id, module_id) DO NOTHING;
