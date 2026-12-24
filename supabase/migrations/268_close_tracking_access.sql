-- ============================================================================
-- Migration 268 : un lien de suivi n'ouvre que son propre travail
--
-- Les règles d'accès publiques vérifiaient qu'un lien de suivi valide EXISTAIT, pas que le
-- visiteur le possédait. Elles sont retirées : la page de suivi, celle du technicien et
-- l'app lisent par des fonctions qui demandent le jeton (get_public_tracking,
-- get_technician_service_orders), et les demandes publiques passent par
-- create_public_service_order. L'équipe garde ses propres règles.
--
-- Ces pages n'ont donc plus de temps réel : elles relisent toutes les 20 s
-- (useRefreshWhileVisible). Une page ouverte avant la mise en ligne ne se met plus à jour
-- seule jusqu'à son rechargement ; rien d'autre ne change pour elle.
--
-- Rejouable.
-- ============================================================================

-- 1. Lecture par « un lien valide existe » -----------------------------------

DROP POLICY IF EXISTS "public view tracking"                    ON public.client_tracking_tokens;
DROP POLICY IF EXISTS "public_view_service_order_via_token"       ON public.service_orders;
DROP POLICY IF EXISTS "service_orders_technician_token_read"      ON public.service_orders;
DROP POLICY IF EXISTS "public_view_service_order_items_via_token" ON public.service_order_items;
DROP POLICY IF EXISTS "soe_public_via_token"                      ON public.service_order_events;
DROP POLICY IF EXISTS "public_view_workflow_instances_via_token"  ON public.workflow_instances;

DROP FUNCTION IF EXISTS public.check_tracking_access(uuid);
DROP FUNCTION IF EXISTS public.check_workflow_tracking_access(uuid);

-- 2. Écriture directe d'un travail ou de ses lignes --------------------------

DROP POLICY IF EXISTS "public_insert_service_orders"      ON public.service_orders;
DROP POLICY IF EXISTS "public_insert_service_order_items" ON public.service_order_items;

-- 3. Abonnements aux notifications (ils contiennent le jeton de suivi) --------
-- Lus et écrits par le serveur seulement (/api/client-push/*), qui n'a pas besoin de règle.

DROP POLICY IF EXISTS "client push public insert"       ON public.client_push_subscriptions;
DROP POLICY IF EXISTS "client push service role select" ON public.client_push_subscriptions;
DROP POLICY IF EXISTS "client push service role delete" ON public.client_push_subscriptions;

-- 4. Seconde barrière, si une règle était rouverte un jour --------------------

REVOKE ALL ON TABLE public.client_push_subscriptions FROM anon, authenticated;
REVOKE ALL ON TABLE public.client_tracking_tokens    FROM anon;
GRANT ALL ON TABLE public.client_push_subscriptions, public.client_tracking_tokens TO service_role;

NOTIFY pgrst, 'reload schema';
