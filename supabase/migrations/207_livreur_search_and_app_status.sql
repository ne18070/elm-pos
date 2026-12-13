-- ============================================================
-- Migration 207 : recherche du livreur par numéro du client, et livreurs sans l'appli
-- ============================================================
--
-- 1. « À prendre » (livreur_claimable_orders, migration 206) : un client appelle
--    le livreur et lui demande de lui apporter sa commande. Le livreur la retrouve
--    par le NUMÉRO du client (p_phone), sans que la liste lui donne les numéros :
--    la recherche se fait ici, seules les commandes du numéro saisi reviennent.
--    7 chiffres au moins (un bout de numéro ne suffit pas à fouiller les clients),
--    trouvés N'IMPORTE OÙ dans le numéro : le livreur tape le numéro du client
--    depuis le début (« 77 123 45 »), comme pour ses commandes attribuées que
--    l'app filtre elle-même. Saisie plus longue que 9 chiffres (+221…) : seuls
--    les 9 derniers comptent (numéro national, avec ou sans +221).
--
-- 2. livreurs_app_status : pour l'équipe de la boutique, chaque livreur a-t-il un
--    compte livreur et l'appli (un téléphone abonné aux alertes de la boutique,
--    partner_push_devices, migration 186/205) ? Sans l'appli, l'app de la boutique
--    propose de le prévenir par WhatsApp (détail de la commande + téléchargement).
--
-- Dépend de : 186 (partner_push_devices), 204 (_member_role), 206 (_my_livreur_id,
-- _livreur_open_count, _livreur_claim_limit).

-- ── 1. « À prendre », avec recherche par numéro ────────────────────────────
-- Nouvel argument : l'ancienne signature est retirée (sinon deux versions de la
-- fonction coexisteraient et l'appel à un seul argument serait ambigu). Les
-- anciennes versions de l'app, qui n'envoient que p_business_id, restent servies.
DROP FUNCTION IF EXISTS public.livreur_claimable_orders(uuid);

CREATE OR REPLACE FUNCTION public.livreur_claimable_orders(p_business_id UUID, p_phone TEXT DEFAULT NULL)
RETURNS TABLE (
  id               uuid,
  created_at       timestamptz,
  status           text,
  delivery_status  text,
  total            numeric,
  customer_name    text,
  delivery_address text,
  item_count       int,
  cash_on_delivery boolean,
  claimed_by_me    boolean,
  claimed_by_other boolean,
  my_open_count    int,
  claim_limit      int
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me     uuid := public._my_livreur_id(p_business_id);
  v_count  int;
  v_digits text := right(regexp_replace(COALESCE(p_phone, ''), '\D', '', 'g'), 9);
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux livreurs de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_phone IS NOT NULL AND length(v_digits) < 7 THEN
    RAISE EXCEPTION 'NUMERO_TROP_COURT: saisissez au moins 7 chiffres du numéro du client'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_count := public._livreur_open_count(v_me);

  RETURN QUERY
  SELECT o.id, o.created_at, o.status::text, o.delivery_status::text, o.total,
         o.customer_name::text, o.delivery_address::text,
         COALESCE((SELECT sum(oi.quantity)::int FROM order_items oi WHERE oi.order_id = o.id), 0),
         (o.status = 'pending' AND o.requested_payment_method = 'cash'),
         o.livreur_claim_id IS NOT DISTINCT FROM v_me,
         o.livreur_claim_id IS NOT NULL AND o.livreur_claim_id <> v_me,
         v_count,
         public._livreur_claim_limit()
    FROM orders o
   WHERE o.business_id = p_business_id
     AND o.delivery_type = 'delivery'
     AND o.livreur_id IS NULL
     AND o.status IN ('pending', 'paid')
     AND o.delivery_status IN ('pending', 'picking')
     AND o.created_at >= now() - interval '7 days'
     AND (p_phone IS NULL
          OR strpos(regexp_replace(COALESCE(o.customer_phone, ''), '\D', '', 'g'), v_digits) > 0)
   ORDER BY o.created_at ASC
   LIMIT 100;
END;
$$;

REVOKE ALL ON FUNCTION public.livreur_claimable_orders(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_claimable_orders(uuid, text) TO authenticated, service_role;


-- ── 2. Livreurs : compte et appli ──────────────────────────────────────────
-- Équipe de la boutique (propriétaire, admin, gérant) uniquement. has_app : un
-- téléphone du compte livreur est abonné aux alertes de CETTE boutique — il a
-- ouvert « Mes livraisons » dans l'appli au moins une fois depuis sa connexion.
CREATE OR REPLACE FUNCTION public.livreurs_app_status(p_business_id UUID)
RETURNS TABLE (
  livreur_id  uuid,
  has_account boolean,
  has_app     boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF COALESCE(public._member_role(p_business_id), '') NOT IN ('owner', 'admin', 'manager') THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé aux responsables de la boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  RETURN QUERY
  SELECT l.id,
         l.user_id IS NOT NULL AND EXISTS (
           SELECT 1 FROM business_members bm
            WHERE bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur'
         ),
         l.user_id IS NOT NULL AND EXISTS (
           SELECT 1 FROM partner_push_devices d
            WHERE d.business_id = l.business_id AND d.user_id = l.user_id
         )
    FROM livreurs l
   WHERE l.business_id = p_business_id
     AND l.is_active;
END;
$$;

REVOKE ALL ON FUNCTION public.livreurs_app_status(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreurs_app_status(uuid) TO authenticated, service_role;
