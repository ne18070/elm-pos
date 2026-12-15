-- ============================================================================
-- Migration 232 : livreur choisi par le client — étape C
--
-- Au checkout (livraison), le client peut donner le code ELM de SON livreur
-- (« LV-7K3Q9P », 230) :
--   1. create_boutique_order garde le choix (orders.client_livreur_*), sans frais de
--      livraison boutique (le client règle son livreur lui-même) et jamais en paiement
--      à la livraison (PAIEMENT_AVANT_LIVREUR_CLIENT) : un livreur qui n'est pas celui
--      de la boutique n'encaisse jamais pour elle ;
--   2. le livreur est prévenu (push 'livreur_client') et lève la main (✋) ou refuse,
--      depuis « Mes livraisons » (livreur_client_requests / respond_client_livreur) ;
--   3. la boutique confie la commande à ce livreur (assign_client_livreur), une fois
--      payée et la main levée, ou écarte ce choix (dismiss_client_livreur) et livre
--      comme d'habitude.
--
-- Livreur « invité » : une fiche `livreurs` de la boutique avec is_guest = true, SANS
-- appartenance à l'équipe (business_members). Il ne voit que les commandes qui lui sont
-- confiées (livreur_my_deliveries), et ne fait que les étapes de livraison (démarrer,
-- j'arrive, non livrée, livrée avec le code). Pas d'encaissement : la commande est
-- payée avant d'être confiée. Fiche inactive (is_active = false) : elle n'apparaît dans
-- aucune liste de livreurs de la boutique ni dans l'attribution habituelle. Créée
-- seulement par assign_client_livreur (garde trg_livreurs_guest_guard).
--
-- À appliquer APRÈS la 231. Rejouable.
-- ============================================================================

-- ── 1. Colonnes ─────────────────────────────────────────────────────────────
ALTER TABLE public.livreurs
  ADD COLUMN IF NOT EXISTS is_guest BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS client_livreur_profile_id UUID REFERENCES public.livreur_profiles(id) ON DELETE SET NULL,
  -- « Awa D. » : ce que la boutique voit du livreur choisi
  ADD COLUMN IF NOT EXISTS client_livreur_label TEXT,
  -- pending : en attente du livreur · raised : ✋ il est d'accord · declined : il refuse
  -- dismissed : la boutique livre elle-même · assigned : confiée à ce livreur
  ADD COLUMN IF NOT EXISTS client_livreur_status TEXT
    CHECK (client_livreur_status IN ('pending', 'raised', 'declined', 'dismissed', 'assigned'));

CREATE INDEX IF NOT EXISTS idx_orders_client_livreur
  ON public.orders (client_livreur_profile_id)
  WHERE client_livreur_profile_id IS NOT NULL AND client_livreur_status IN ('pending', 'raised');

-- ── 2. Fiche invitée : créée seulement par assign_client_livreur ───────────
CREATE OR REPLACE FUNCTION public._livreurs_guest_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.is_guest
     AND (TG_OP = 'INSERT' OR NOT OLD.is_guest OR NEW.user_id IS DISTINCT FROM OLD.user_id)
     AND current_setting('elm.guest_livreur', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'ACCES_REFUSE: fiche de livreur invité réservée à ELM' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._livreurs_guest_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreurs_guest_guard ON public.livreurs;
CREATE TRIGGER trg_livreurs_guest_guard
  BEFORE INSERT OR UPDATE OF is_guest, user_id ON public.livreurs
  FOR EACH ROW EXECUTE FUNCTION public._livreurs_guest_guard();

-- Profil (230) : aussi pour une fiche invitée (sa création est contrôlée ci-dessus)
CREATE OR REPLACE FUNCTION public._livreurs_sync_profile()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.user_id IS NOT DISTINCT FROM OLD.user_id THEN
    IF NEW.profile_id IS NOT DISTINCT FROM OLD.profile_id OR NEW.profile_id IS NULL THEN
      RETURN NEW;
    END IF;
    NEW.profile_id := CASE
      WHEN NEW.is_guest OR public._is_livreur_member(NEW.business_id, NEW.user_id)
        THEN (SELECT id FROM livreur_profiles WHERE user_id = NEW.user_id)
      END;
    RETURN NEW;
  END IF;

  IF NEW.user_id IS NOT NULL AND (NEW.is_guest OR public._is_livreur_member(NEW.business_id, NEW.user_id)) THEN
    NEW.profile_id := public._ensure_livreur_profile(NEW.user_id, NEW.name, NEW.phone);
  ELSE
    NEW.profile_id := NULL;
  END IF;
  RETURN NEW;
END;
$$;

-- ── 3. Accès du livreur invité ─────────────────────────────────────────────
-- Sa fiche : invitée, à son compte. Les commandes confiées passent par livreur_id.
CREATE OR REPLACE FUNCTION public.is_my_livreur(p_livreur_id UUID)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_livreur_id IS NOT NULL AND EXISTS (
    SELECT 1
      FROM livreurs l
     WHERE l.id = p_livreur_id
       AND l.user_id = auth.uid()
       AND (
         l.is_guest
         OR EXISTS (SELECT 1 FROM business_members bm
                     WHERE bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur')
       )
  );
$$;
REVOKE ALL ON FUNCTION public.is_my_livreur(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_my_livreur(uuid) TO authenticated, service_role;

-- Étapes de livraison : l'équipe, le livreur attribué, ou le livreur invité à qui
-- elle est confiée. Encaisser passe aussi par ici, mais une commande confiée à un
-- invité est déjà payée (rien à encaisser).
CREATE OR REPLACE FUNCTION public._assert_order_delivery_access(p_business_id UUID, p_livreur_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
BEGIN
  IF auth.role() IS NOT DISTINCT FROM 'service_role'
     OR COALESCE(public.is_superadmin(), false) THEN
    RETURN;
  END IF;

  v_role := CASE WHEN auth.uid() IS NULL THEN NULL ELSE public._member_role(p_business_id) END;

  IF v_role IS NULL THEN
    IF auth.uid() IS NOT NULL AND EXISTS (
      SELECT 1 FROM livreurs l
       WHERE l.id = p_livreur_id AND l.business_id = p_business_id
         AND l.is_guest AND l.user_id = auth.uid()
    ) THEN
      RETURN;
    END IF;
    RAISE EXCEPTION 'ACCES_REFUSE: vous n''êtes pas membre de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_role = 'livreur' AND NOT public.is_my_livreur(p_livreur_id) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: cette commande ne vous est pas attribuée'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_order_delivery_access(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._assert_order_delivery_access(uuid, uuid) TO authenticated, service_role;

-- « Non livrée » (218) : la boutique est aussi alertée quand c'est un livreur invité
CREATE OR REPLACE FUNCTION public.report_delivery_failed(p_order_id uuid, p_reason text, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
  v_note  text := nullif(left(btrim(COALESCE(p_note, '')), 160), '');
  v_role  text;
BEGIN
  IF p_reason IS NULL OR p_reason NOT IN ('absent', 'unreachable', 'address', 'refused', 'postponed') THEN
    RAISE EXCEPTION 'Choisissez pourquoi la commande n''a pas été livrée.';
  END IF;

  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  -- Réponse perdue (réseau) ou double appui : déjà noté
  IF v_order.delivery_failed_at IS NOT NULL AND v_order.delivery_status = 'assigned' THEN
    RETURN;
  END IF;
  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status IS DISTINCT FROM 'out_for_delivery' THEN
    RAISE EXCEPTION 'Cette commande n''est pas en cours de livraison.';
  END IF;

  UPDATE orders
     SET delivery_status        = 'assigned',
         out_for_delivery_at    = NULL,
         delivery_failed_reason = p_reason,
         delivery_failed_note   = v_note,
         delivery_failed_count  = delivery_failed_count + 1,
         delivery_failed_at     = clock_timestamp(),
         updated_at             = now()
   WHERE id = p_order_id;

  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'delivery_failed',
    jsonb_strip_nulls(jsonb_build_object(
      'reason', p_reason, 'note', v_note, 'attempt', v_order.delivery_failed_count + 1,
      'livreur_id', v_order.livreur_id)));

  -- Signalée par la boutique elle-même : inutile de l'alerter. Livreur de l'équipe
  -- (rôle livreur) ou invité (pas membre) : alerte.
  v_role := CASE WHEN auth.uid() IS NULL THEN NULL ELSE public._member_role(v_order.business_id) END;
  IF auth.uid() IS NOT NULL AND (v_role = 'livreur' OR v_role IS NULL)
     AND public._shop_has_alert_targets(v_order.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'delivery_failed', 'orderId', p_order_id));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.report_delivery_failed(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_delivery_failed(uuid, text, text) TO authenticated, service_role;

-- Téléphones d'un livreur : ceux enregistrés pour la boutique ; invité, tous les siens
CREATE OR REPLACE FUNCTION public.livreur_alert_recipients(p_livreur_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', coalesce((
      SELECT jsonb_agg(DISTINCT d.fcm_token)
        FROM livreurs l
        JOIN partner_push_devices d
          ON d.user_id = l.user_id
         AND (l.is_guest OR d.business_id = l.business_id)
       WHERE l.id = p_livreur_id
         AND (
           l.is_guest
           OR EXISTS (SELECT 1 FROM business_members bm
                       WHERE bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur')
         )
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.livreur_alert_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.livreur_alert_recipients(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public._alert_livreur_assigned()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM livreurs l
      JOIN partner_push_devices d
        ON d.user_id = l.user_id AND (l.is_guest OR d.business_id = l.business_id)
     WHERE l.id = NEW.livreur_id
  ) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_assigned', 'orderId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._alert_livreur_assigned() FROM PUBLIC, anon, authenticated;

-- Livraisons de toutes mes boutiques (231) + celles confiées comme invité
CREATE OR REPLACE FUNCTION public.livreur_my_deliveries()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(item ORDER BY created_at)
      FROM (
        SELECT o.created_at,
               to_jsonb(o) - 'payment_token'
               || jsonb_build_object(
                    'business_name', b.name,
                    'currency', COALESCE(b.currency, 'XOF'),
                    'guest', l.is_guest,
                    'livreur', jsonb_build_object('name', l.name, 'phone', l.phone),
                    'claim', (SELECT jsonb_build_object('name', c.name) FROM livreurs c WHERE c.id = o.livreur_claim_id),
                    'items', COALESCE((SELECT jsonb_agg(to_jsonb(i)) FROM order_items i WHERE i.order_id = o.id), '[]'::jsonb),
                    'payments', COALESCE((SELECT jsonb_agg(to_jsonb(p)) FROM payments p WHERE p.order_id = o.id), '[]'::jsonb)
                  ) AS item
          FROM livreurs l
          JOIN orders o ON o.livreur_id = l.id AND o.business_id = l.business_id
          JOIN businesses b ON b.id = o.business_id
         WHERE l.user_id = v_uid
           AND (l.is_guest OR public._is_livreur_member(l.business_id, v_uid))
           AND o.status IN ('pending', 'paid')
           AND (o.delivery_status IN ('pending', 'picking', 'assigned', 'out_for_delivery')
                OR o.delivered_at >= NOW() - INTERVAL '24 hours')
         ORDER BY o.created_at
         LIMIT 300
      ) t
  ), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.livreur_my_deliveries() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_my_deliveries() TO authenticated, service_role;

-- ── 4. Checkout : le client donne le code de son livreur ───────────────────
-- Même corps que la 217, plus order_data.livreur_code (livraison seulement).
CREATE OR REPLACE FUNCTION public.create_boutique_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip       text := public._request_client_ip();
  v_phone    text := regexp_replace(COALESCE(order_data->>'customer_phone', ''), '\D', '', 'g');
  v_phone2   text := btrim(COALESCE(order_data->>'customer_phone2', ''));
  v_result   jsonb;
  v_method   text := order_data->>'payment_method';
  v_location jsonb;
  v_known    numeric;
  v_code     text := upper(regexp_replace(COALESCE(order_data->>'livreur_code', ''), '[^A-Za-z0-9]', '', 'g'));
  v_profile  livreur_profiles;
BEGIN
  IF v_ip IS NOT NULL
     AND NOT public.check_rate_limit('boutique_order_ip:' || v_ip, 30, 600) THEN
    RAISE EXCEPTION 'Trop de commandes en peu de temps. Réessayez dans quelques minutes.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_phone <> ''
     AND NOT public.check_rate_limit(
       'boutique_order_phone:' || COALESCE(order_data->>'business_id', '') || ':' || v_phone, 5, 600) THEN
    RAISE EXCEPTION 'Vous avez déjà passé plusieurs commandes. Réessayez dans quelques minutes ou contactez la boutique.'
      USING ERRCODE = 'check_violation';
  END IF;

  -- Livreur du client (232) : vérifié AVANT de créer la commande
  IF v_code <> '' AND COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery' THEN
    IF v_code LIKE 'LV%' AND length(v_code) = 8 THEN
      v_code := substr(v_code, 3);
    END IF;
    SELECT * INTO v_profile FROM livreur_profiles WHERE code = 'LV-' || v_code;
    IF v_profile.id IS NULL THEN
      RAISE EXCEPTION 'CODE_LIVREUR_INCONNU: aucun livreur avec ce code. Vérifiez-le avec votre livreur.'
        USING ERRCODE = 'check_violation';
    END IF;
    IF COALESCE(v_method, 'cash') = 'cash' THEN
      RAISE EXCEPTION 'PAIEMENT_AVANT_LIVREUR_CLIENT: avec votre propre livreur, payez la boutique avant la livraison (mobile money ou lien de paiement).'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_result := public._create_boutique_order_impl(order_data);

  IF v_method NOT IN ('cash', 'mobile_money', 'lien_paiement') THEN
    v_method := NULL;
  END IF;
  IF COALESCE(order_data->>'delivery_type', 'pickup') = 'delivery' THEN
    v_location := public._clean_delivery_location(order_data->'delivery_location');

    IF v_profile.id IS NOT NULL THEN
      -- Le client règle son livreur lui-même : pas de frais de livraison boutique
      UPDATE public.orders
         SET total                     = total - COALESCE(delivery_fee, 0),
             delivery_fee              = 0,
             delivery_fee_open         = false,
             client_livreur_profile_id = v_profile.id,
             client_livreur_label      = public._short_person_name(v_profile.name),
             client_livreur_status     = 'pending'
       WHERE id = (v_result->>'id')::uuid;
    ELSE
      -- Frais non annoncés au client (217) : la boutique les fixera. Ancienne version de
      -- l'appli comprise : elle n'affiche aucun frais, même si la boutique en a réglé.
      SELECT public._boutique_delivery_fee_known(o.business_id, o.subtotal, v_location,
               COALESCE(order_data->'delivery_fee_by_distance' = 'true'::jsonb, false))
        INTO v_known FROM public.orders o WHERE o.id = (v_result->>'id')::uuid;
      UPDATE public.orders SET delivery_fee_open = true
       WHERE id = (v_result->>'id')::uuid AND delivery_fee = 0 AND v_known IS DISTINCT FROM 0;
    END IF;
  END IF;
  IF v_phone2 !~ '^[0-9+() ./-]{7,30}$'
     OR length(regexp_replace(v_phone2, '\D', '', 'g')) < 7
     OR public.normalize_phone(v_phone2) IS NOT DISTINCT FROM public.normalize_phone(v_phone) THEN
    v_phone2 := NULL;
  END IF;

  IF v_method IS NOT NULL OR v_location IS NOT NULL OR v_phone2 IS NOT NULL THEN
    UPDATE public.orders
       SET requested_payment_method = COALESCE(v_method, requested_payment_method),
           delivery_location        = COALESCE(v_location, delivery_location),
           customer_phone2          = COALESCE(v_phone2, customer_phone2)
     WHERE id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;
GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;

-- ── 5. Côté livreur : demandes des clients ─────────────────────────────────
-- Commandes où un client l'a choisi, pas encore confiées (7 jours). Ce qu'il faut pour
-- décider : boutique, prénom du client, quartier / adresse, montant. Pas de téléphone :
-- il l'aura une fois la commande confiée.
CREATE OR REPLACE FUNCTION public.livreur_client_requests()
RETURNS TABLE (
  id               UUID,
  created_at       TIMESTAMPTZ,
  business_id      UUID,
  business_name    TEXT,
  business_address TEXT,
  customer_name    TEXT,
  delivery_address TEXT,
  item_count       INT,
  paid             BOOLEAN,
  raised           BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT o.id, o.created_at, b.id, b.name, b.address,
         split_part(btrim(COALESCE(o.customer_name, '')), ' ', 1),
         o.delivery_address,
         COALESCE((SELECT sum(oi.quantity)::int FROM order_items oi WHERE oi.order_id = o.id), 0),
         o.status = 'paid',
         o.client_livreur_status = 'raised'
    FROM orders o
    JOIN livreur_profiles p ON p.id = o.client_livreur_profile_id AND p.user_id = auth.uid()
    JOIN businesses b ON b.id = o.business_id
   WHERE o.client_livreur_status IN ('pending', 'raised')
     AND o.livreur_id IS NULL
     AND o.status IN ('pending', 'paid')
     AND o.created_at > NOW() - INTERVAL '7 days'
   ORDER BY o.created_at DESC;
$$;
REVOKE ALL ON FUNCTION public.livreur_client_requests() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.livreur_client_requests() TO authenticated, service_role;

-- ✋ D'accord pour livrer (raised) ou refus (declined). Changer d'avis : possible tant
-- que la boutique ne l'a pas confiée.
CREATE OR REPLACE FUNCTION public.respond_client_livreur(p_order_id UUID, p_accept BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  SELECT o.* INTO v_order
    FROM orders o
    JOIN livreur_profiles p ON p.id = o.client_livreur_profile_id AND p.user_id = auth.uid()
   WHERE o.id = p_order_id
   FOR UPDATE OF o;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'DEMANDE_INTROUVABLE' USING ERRCODE = 'P0002';
  END IF;
  IF v_order.client_livreur_status NOT IN ('pending', 'raised') OR v_order.livreur_id IS NOT NULL
     OR v_order.status NOT IN ('pending', 'paid') THEN
    RAISE EXCEPTION 'DEMANDE_EXPIREE' USING ERRCODE = '22023';
  END IF;

  UPDATE orders
     SET client_livreur_status = CASE WHEN COALESCE(p_accept, false) THEN 'raised' ELSE 'declined' END,
         updated_at = NOW()
   WHERE id = p_order_id;

  PERFORM public._support_log(v_order.business_id, 'order', p_order_id,
    CASE WHEN COALESCE(p_accept, false) THEN 'client_livreur_raised' ELSE 'client_livreur_declined' END,
    jsonb_build_object('profile_id', v_order.client_livreur_profile_id));

  IF public._shop_has_alert_targets(v_order.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object(
      'kind', 'client_livreur', 'orderId', p_order_id,
      'event', CASE WHEN COALESCE(p_accept, false) THEN 'raised' ELSE 'declined' END));
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.respond_client_livreur(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_client_livreur(uuid, boolean) TO authenticated, service_role;

-- ── 6. Côté boutique ────────────────────────────────────────────────────────
-- Confier la commande au livreur du client : payée, main levée, à livrer.
CREATE OR REPLACE FUNCTION public.assign_client_livreur(p_order_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order   orders%ROWTYPE;
  v_profile livreur_profiles;
  v_livreur livreurs%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;
  IF v_order.client_livreur_status IS DISTINCT FROM 'raised' THEN
    RAISE EXCEPTION 'LIVREUR_CLIENT_PAS_PRET: le livreur du client n''a pas encore accepté cette livraison'
      USING ERRCODE = '22023';
  END IF;
  IF v_order.status <> 'paid' THEN
    RAISE EXCEPTION 'ENCAISSER_AVANT_LIVREUR_CLIENT: encaissez la commande avant de la confier au livreur du client'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_profile FROM livreur_profiles WHERE id = v_order.client_livreur_profile_id;
  IF v_profile.id IS NULL THEN
    RAISE EXCEPTION 'Livreur introuvable';
  END IF;

  -- Déjà livreur de la boutique : sa fiche habituelle. Sinon une fiche invitée.
  SELECT * INTO v_livreur FROM livreurs
   WHERE business_id = v_order.business_id AND user_id = v_profile.user_id;
  PERFORM set_config('elm.guest_livreur', 'on', true);
  IF v_livreur.id IS NULL THEN
    INSERT INTO livreurs (business_id, name, phone, is_active, user_id, is_guest, notes)
    VALUES (v_order.business_id, v_profile.name, COALESCE(v_profile.phone, ''), false, v_profile.user_id, true,
            'Livreur choisi par un client')
    RETURNING * INTO v_livreur;
  ELSIF NOT public._is_livreur_member(v_order.business_id, v_profile.user_id) AND NOT v_livreur.is_guest THEN
    -- Ancien livreur de la boutique, plus dans l'équipe : il livre cette commande en invité
    UPDATE livreurs SET is_guest = true WHERE id = v_livreur.id RETURNING * INTO v_livreur;
  END IF;
  PERFORM set_config('elm.guest_livreur', 'off', true);

  UPDATE orders
     SET livreur_id            = v_livreur.id,
         livreur_claim_id      = NULL,
         delivery_status       = CASE WHEN delivery_status IN ('pending', 'picking') THEN 'assigned' ELSE delivery_status END,
         client_livreur_status = 'assigned',
         updated_at            = NOW()
   WHERE id = p_order_id;

  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'client_livreur_assigned',
    jsonb_build_object('profile_id', v_profile.id, 'livreur_id', v_livreur.id));
END;
$$;
REVOKE ALL ON FUNCTION public.assign_client_livreur(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_client_livreur(uuid) TO authenticated, service_role;

-- La boutique écarte le livreur du client et livre comme d'habitude
CREATE OR REPLACE FUNCTION public.dismiss_client_livreur(p_order_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;
  PERFORM public._assert_order_access(v_order.business_id);
  IF v_order.client_livreur_status NOT IN ('pending', 'raised', 'declined') THEN
    RETURN;
  END IF;
  UPDATE orders SET client_livreur_status = 'dismissed', updated_at = NOW() WHERE id = p_order_id;
  PERFORM public._support_log(v_order.business_id, 'order', p_order_id, 'client_livreur_dismissed',
    jsonb_build_object('profile_id', v_order.client_livreur_profile_id));
END;
$$;
REVOKE ALL ON FUNCTION public.dismiss_client_livreur(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dismiss_client_livreur(uuid) TO authenticated, service_role;

-- ── 7. Alerte au livreur choisi ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.client_livreur_recipients(p_order_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', COALESCE((
      SELECT jsonb_agg(DISTINCT d.fcm_token)
        FROM orders o
        JOIN livreur_profiles p ON p.id = o.client_livreur_profile_id
        JOIN partner_push_devices d ON d.user_id = p.user_id
       WHERE o.id = p_order_id AND o.client_livreur_status = 'pending'
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.client_livreur_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.client_livreur_recipients(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public._alert_client_livreur()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.client_livreur_status = 'pending'
     AND (TG_OP = 'INSERT' OR OLD.client_livreur_status IS DISTINCT FROM 'pending') THEN
    BEGIN
      PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_client', 'orderId', NEW.id));
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'livreur_client alert: %', SQLERRM;
    END;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._alert_client_livreur() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_client_livreur_alert ON public.orders;
CREATE TRIGGER trg_orders_client_livreur_alert
  AFTER UPDATE OF client_livreur_status ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public._alert_client_livreur();
