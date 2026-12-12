-- ============================================================================
-- Migration 204 : livraison des commandes en ligne — rôle « Livreur »,
-- statuts « À livrer » / « En cours de livraison », paiement à la livraison
--
-- Parcours d'une commande en ligne (source = 'boutique') à LIVRER :
--
--   payée d'avance (Mobile Money, lien, ou encaissée en boutique) :
--     Encaisser → Attribuer au livreur → Sortir pour livraison → Livrée
--
--   paiement à la livraison (le client a choisi « À la livraison ») :
--     Attribuer au livreur → Sortir pour livraison → (livreur) Encaisser → Livrée
--
-- 1. orders.requested_payment_method : le mode choisi par le client à la commande
--    (cash / mobile_money / lien_paiement). L'app et la vitrine l'envoyaient déjà
--    mais create_boutique_order ne le gardait pas : impossible de savoir qu'une
--    commande se paie à la livraison.
-- 2. delivery_status : + 'assigned' (« À livrer », attribuée à un livreur) et
--    'out_for_delivery' (« En cours de livraison »).
-- 3. Rôle 'livreur' (business_members / users) : un compte qui se connecte, ne
--    voit QUE les commandes qui lui sont attribuées, peut les sortir, les
--    encaisser et les marquer livrées — ni annuler, ni rembourser, ni attribuer.
--    livreurs.user_id relie la fiche livreur (nom, téléphone) à ce compte ; la
--    fiche est créée automatiquement quand un membre reçoit le rôle.
-- 4. RPC : assign_order_livreur, start_order_delivery ; complete_order_payment et
--    confirm_order_delivery acceptent le livreur attribué. Une commande en ligne
--    à livrer ne peut plus être marquée livrée tant qu'elle n'est pas soldée.
--    confirm_order_delivery et start_order_picking ne vérifiaient pas l'appelant.
-- ============================================================================


-- ── 1. Mode de paiement demandé par le client ──────────────────────────────
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS requested_payment_method TEXT DEFAULT NULL;

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_requested_payment_method_check;
ALTER TABLE public.orders
  ADD CONSTRAINT orders_requested_payment_method_check
  CHECK (requested_payment_method IS NULL
         OR requested_payment_method IN ('cash', 'mobile_money', 'lien_paiement'));

-- L'enveloppe (163) délègue toujours à _create_boutique_order_impl, puis note le
-- mode choisi. La mise à jour ne touche ni status ni delivery_status : le trigger
-- de notification client (183) ne se déclenche pas.
CREATE OR REPLACE FUNCTION public.create_boutique_order(order_data JSONB)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ip     text := public._request_client_ip();
  v_phone  text := regexp_replace(COALESCE(order_data->>'customer_phone', ''), '\D', '', 'g');
  v_result jsonb;
  v_method text := order_data->>'payment_method';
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

  v_result := public._create_boutique_order_impl(order_data);

  IF v_method IN ('cash', 'mobile_money', 'lien_paiement') THEN
    UPDATE public.orders
       SET requested_payment_method = v_method
     WHERE id = (v_result->>'id')::uuid;
  END IF;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_boutique_order(JSONB) TO anon, authenticated, service_role;


-- ── 2. Nouveaux statuts de livraison ───────────────────────────────────────
DO $$
DECLARE
  c record;
BEGIN
  -- Contrainte créée en ligne (003 / 013) : nom généré, on la retrouve par son texte
  FOR c IN
    SELECT conname FROM pg_constraint
     WHERE conrelid = 'public.orders'::regclass
       AND contype = 'c'
       AND pg_get_constraintdef(oid) ILIKE '%delivery_status%'
  LOOP
    EXECUTE format('ALTER TABLE public.orders DROP CONSTRAINT %I', c.conname);
  END LOOP;
END;
$$;

ALTER TABLE public.orders
  ADD CONSTRAINT orders_delivery_status_check
  CHECK (delivery_status IN ('pending', 'picking', 'assigned', 'out_for_delivery', 'delivered'));

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS out_for_delivery_at TIMESTAMPTZ DEFAULT NULL;


-- ── 3. Rôle « livreur » ────────────────────────────────────────────────────
ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_role_check;
ALTER TABLE public.users
  ADD CONSTRAINT users_role_check
  CHECK (role IN ('owner', 'admin', 'manager', 'staff', 'livreur'));

ALTER TABLE public.business_members DROP CONSTRAINT IF EXISTS business_members_role_check;
ALTER TABLE public.business_members
  ADD CONSTRAINT business_members_role_check
  CHECK (role IN ('owner', 'admin', 'manager', 'staff', 'livreur'));

-- Fiche livreur ↔ compte
ALTER TABLE public.livreurs
  ADD COLUMN IF NOT EXISTS user_id UUID REFERENCES public.users(id) ON DELETE SET NULL;

CREATE UNIQUE INDEX IF NOT EXISTS livreurs_business_user_unique
  ON public.livreurs (business_id, user_id) WHERE user_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_orders_livreur
  ON public.orders (livreur_id) WHERE livreur_id IS NOT NULL;

-- Un membre qui reçoit le rôle livreur a sa fiche (créée ou réactivée)
CREATE OR REPLACE FUNCTION public._sync_livreur_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name  text;
BEGIN
  IF NEW.role <> 'livreur' THEN
    RETURN NEW;
  END IF;

  -- users n'a pas de téléphone : la fiche est complétée depuis /livreurs
  SELECT COALESCE(NULLIF(u.full_name, ''), split_part(COALESCE(u.email, ''), '@', 1), 'Livreur')
    INTO v_name
    FROM users u WHERE u.id = NEW.user_id;

  IF EXISTS (SELECT 1 FROM livreurs WHERE business_id = NEW.business_id AND user_id = NEW.user_id) THEN
    UPDATE livreurs SET is_active = true
     WHERE business_id = NEW.business_id AND user_id = NEW.user_id;
  ELSE
    INSERT INTO livreurs (business_id, name, phone, is_active, user_id)
    VALUES (NEW.business_id, COALESCE(v_name, 'Livreur'), '', true, NEW.user_id);
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._sync_livreur_profile() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_business_members_livreur ON public.business_members;
CREATE TRIGGER trg_business_members_livreur
  AFTER INSERT OR UPDATE OF role ON public.business_members
  FOR EACH ROW EXECUTE FUNCTION public._sync_livreur_profile();

-- Rôle de l'appelant dans un établissement donné (null : pas membre)
CREATE OR REPLACE FUNCTION public._member_role(p_business_id UUID)
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
           WHEN EXISTS (SELECT 1 FROM businesses b WHERE b.id = p_business_id AND b.owner_id = auth.uid())
           THEN 'owner'
           ELSE (SELECT bm.role FROM business_members bm
                  WHERE bm.business_id = p_business_id AND bm.user_id = auth.uid())
         END;
$$;

REVOKE ALL ON FUNCTION public._member_role(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._member_role(uuid) TO authenticated, service_role;

-- Vrai si la fiche livreur est celle de l'appelant ET qu'il est livreur de cet
-- établissement : une fiche rattachée (par erreur ou malveillance) à un compte
-- extérieur à la boutique n'ouvre aucune commande.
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
      JOIN business_members bm
        ON bm.business_id = l.business_id
       AND bm.user_id = l.user_id
       AND bm.role = 'livreur'
     WHERE l.id = p_livreur_id
       AND l.user_id = auth.uid()
  );
$$;

REVOKE ALL ON FUNCTION public.is_my_livreur(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_my_livreur(uuid) TO authenticated, service_role;


-- ── 4. Accès : un livreur ne touche qu'à SES commandes ─────────────────────

-- Encaisser / annuler / rembourser (174) : membres de l'établissement, SAUF un
-- livreur (il passe par _assert_order_delivery_access, limité à ses commandes).
CREATE OR REPLACE FUNCTION public._assert_order_access(p_business_id UUID)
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
    RAISE EXCEPTION 'ACCES_REFUSE: vous n''êtes pas membre de cet établissement'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_role = 'livreur' THEN
    RAISE EXCEPTION 'ACCES_REFUSE: action réservée à l''équipe de la boutique'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public._assert_order_access(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._assert_order_access(uuid) TO authenticated, service_role;

-- Étapes de livraison : l'équipe, ou le livreur à qui la commande est attribuée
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

-- Lecture : un livreur voit en plus (en pratique : seulement) les commandes qui
-- lui sont attribuées. order_items / payments suivent : leurs policies passent
-- par une sous-requête sur orders, filtrée par cette même RLS.
DROP POLICY IF EXISTS "orders_select" ON public.orders;
CREATE POLICY "orders_select" ON public.orders FOR SELECT
  USING (
    business_id = get_user_business_id()
    AND (
      cashier_id = auth.uid()
      OR public.can_view_all_orders()
      OR public.is_my_livreur(livreur_id)
    )
  );


-- ── 5. Étapes ──────────────────────────────────────────────────────────────

-- Attribuer (ou retirer, p_livreur_id NULL) une commande à un livreur.
-- Équipe de la boutique uniquement. Une commande sortie peut changer de livreur
-- (elle reste « en cours de livraison ») ; retirer le livreur la ramène « à préparer ».
CREATE OR REPLACE FUNCTION public.assign_order_livreur(p_order_id UUID, p_livreur_id UUID)
RETURNS void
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

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;

  IF p_livreur_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM livreurs WHERE id = p_livreur_id AND business_id = v_order.business_id AND is_active
  ) THEN
    RAISE EXCEPTION 'Livreur introuvable ou désactivé';
  END IF;

  UPDATE orders
     SET livreur_id      = p_livreur_id,
         delivery_status = CASE
                             WHEN p_livreur_id IS NULL AND delivery_status IN ('assigned', 'out_for_delivery')
                               THEN 'pending'
                             WHEN p_livreur_id IS NOT NULL AND delivery_status IN ('pending', 'picking')
                               THEN 'assigned'
                             ELSE delivery_status
                           END,
         out_for_delivery_at = CASE WHEN p_livreur_id IS NULL THEN NULL ELSE out_for_delivery_at END,
         updated_at      = NOW()
   WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_order_livreur(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_order_livreur(uuid, uuid) TO authenticated, service_role;

-- « Sortir pour livraison » : l'équipe ou le livreur attribué
CREATE OR REPLACE FUNCTION public.start_order_delivery(p_order_id UUID)
RETURNS void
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

  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  IF v_order.delivery_type IS DISTINCT FROM 'delivery' THEN
    RAISE EXCEPTION 'Cette commande est à retirer en boutique, pas à livrer';
  END IF;

  IF v_order.status NOT IN ('pending', 'paid') OR v_order.delivery_status = 'delivered' THEN
    RAISE EXCEPTION 'Cette commande est déjà livrée ou close';
  END IF;

  IF v_order.delivery_status = 'out_for_delivery' THEN
    RETURN;  -- déjà sortie (double clic, deux appareils)
  END IF;

  UPDATE orders
     SET delivery_status     = 'out_for_delivery',
         out_for_delivery_at = NOW(),
         updated_at          = NOW()
   WHERE id = p_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.start_order_delivery(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_order_delivery(uuid) TO authenticated, service_role;

-- Préparation (picking) : contrôle d'accès ajouté, corps 015 sinon
CREATE OR REPLACE FUNCTION public.start_order_picking(p_order_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business uuid;
BEGIN
  SELECT business_id INTO v_business FROM orders WHERE id = p_order_id;
  IF v_business IS NULL THEN
    RETURN;
  END IF;
  PERFORM public._assert_order_access(v_business);

  UPDATE orders
  SET delivery_status = 'picking',
      updated_at      = NOW()
  WHERE id = p_order_id
    AND status IN ('paid', 'pending')
    AND delivery_status = 'pending';
END;
$$;

REVOKE ALL ON FUNCTION public.start_order_picking(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_order_picking(uuid) TO authenticated, service_role;

-- Livrée / retirée : l'équipe ou le livreur attribué. Une commande en ligne à
-- livrer doit être soldée avant (paiement à la livraison : le livreur encaisse
-- d'abord). Les autres cas (acompte en caisse, retrait) gardent la règle 015.
CREATE OR REPLACE FUNCTION public.confirm_order_delivery(
  p_order_id     UUID,
  p_delivered_by UUID
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order orders%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable ou déjà livrée';
  END IF;

  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  IF v_order.source = 'boutique' AND v_order.delivery_type = 'delivery' AND v_order.status <> 'paid' THEN
    RAISE EXCEPTION 'ENCAISSER_AVANT_LIVRAISON: encaissez la commande avant de la marquer livrée';
  END IF;

  UPDATE orders
  SET delivery_status = 'delivered',
      delivered_by    = COALESCE(auth.uid(), p_delivered_by),
      delivered_at    = NOW(),
      updated_at      = NOW()
  WHERE id = p_order_id
    AND status IN ('paid', 'pending')
    AND delivery_status IN ('pending', 'picking', 'assigned', 'out_for_delivery');

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable ou déjà livrée';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_order_delivery(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirm_order_delivery(uuid, uuid) TO authenticated, service_role;

-- Encaisser : corps 197, le livreur attribué peut encaisser sa commande
CREATE OR REPLACE FUNCTION public.complete_order_payment(
  p_order_id UUID,
  p_method   TEXT,
  p_amount   NUMERIC
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order      orders%ROWTYPE;
  v_total_paid NUMERIC;
  v_due        NUMERIC;
  v_item       order_items%ROWTYPE;
BEGIN
  -- Verrouiller la commande
  SELECT * INTO v_order FROM orders WHERE id = p_order_id FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Commande introuvable';
  END IF;

  PERFORM public._assert_order_delivery_access(v_order.business_id, v_order.livreur_id);

  IF v_order.status NOT IN ('pending') THEN
    RAISE EXCEPTION 'Cette commande ne peut plus recevoir de paiement complémentaire (statut : %)', v_order.status;
  END IF;

  IF p_amount <= 0 THEN
    RAISE EXCEPTION 'Le montant doit être positif';
  END IF;

  -- Reste dû, relu sous le verrou
  SELECT COALESCE(SUM(amount), 0) INTO v_total_paid
  FROM payments WHERE order_id = p_order_id;
  v_due := v_order.total - v_total_paid;

  IF p_amount > v_due + 0.01 THEN
    RAISE EXCEPTION 'MONTANT_SUPERIEUR_AU_RESTE: le reste dû est de % (un paiement a pu être enregistré entre-temps). Actualisez la commande.',
      GREATEST(v_due, 0);
  END IF;

  -- Insérer le paiement complémentaire (orders.amount_paid suit via le trigger
  -- payments_sync_order_amount_paid, migration 112)
  INSERT INTO payments (order_id, method, amount)
  VALUES (p_order_id, p_method, p_amount);

  v_total_paid := v_total_paid + p_amount;

  -- Marquer comme payée si solde atteint
  IF v_total_paid >= v_order.total - 0.01 THEN
    UPDATE orders SET status = 'paid', updated_at = NOW() WHERE id = p_order_id;

    -- Commandes WhatsApp : stock décrémenté au paiement (les autres l'ont été à
    -- la création). stock_qty NULL = pas encore décrémenté → idempotent.
    IF v_order.source = 'whatsapp' THEN
      FOR v_item IN
        SELECT * FROM order_items
        WHERE order_id = p_order_id AND stock_qty IS NULL AND product_id IS NOT NULL
      LOOP
        PERFORM public.decrement_stock(v_item.product_id, v_item.quantity, p_order_id);
        UPDATE order_items SET stock_qty = v_item.quantity WHERE id = v_item.id;
      END LOOP;
    END IF;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_order_payment(uuid, text, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_order_payment(uuid, text, numeric) TO authenticated, service_role;

-- ── 6. Rattacher une fiche livreur existante à un compte livreur ──────────
-- Une fiche créée avant les comptes (nom, téléphone, historique de commandes)
-- est reliée au compte du livreur ; la fiche créée automatiquement pour ce
-- compte (trigger ci-dessus) est alors détachée et désactivée.
CREATE OR REPLACE FUNCTION public.link_livreur_account(p_livreur_id UUID, p_user_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business_id uuid;
  v_role        text;
BEGIN
  SELECT business_id INTO v_business_id FROM livreurs WHERE id = p_livreur_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Livreur introuvable';
  END IF;

  v_role := public._member_role(v_business_id);
  IF v_role IS NULL OR v_role NOT IN ('owner', 'admin', 'manager') THEN
    RAISE EXCEPTION 'ACCES_REFUSE: action réservée aux responsables de la boutique';
  END IF;

  IF p_user_id IS NULL THEN
    UPDATE livreurs SET user_id = NULL WHERE id = p_livreur_id;
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM business_members
     WHERE business_id = v_business_id AND user_id = p_user_id AND role = 'livreur'
  ) THEN
    RAISE EXCEPTION 'Ce compte n''a pas le rôle Livreur dans cet établissement';
  END IF;

  -- Les commandes en cours de l'ancienne fiche suivent le compte
  UPDATE orders o SET livreur_id = p_livreur_id
    FROM livreurs l
   WHERE l.business_id = v_business_id AND l.user_id = p_user_id AND l.id <> p_livreur_id
     AND o.livreur_id = l.id
     AND o.delivery_status IN ('assigned', 'out_for_delivery');

  UPDATE livreurs SET user_id = NULL, is_active = false
   WHERE business_id = v_business_id AND user_id = p_user_id AND id <> p_livreur_id;

  UPDATE livreurs SET user_id = p_user_id, is_active = true WHERE id = p_livreur_id;
END;
$$;

REVOKE ALL ON FUNCTION public.link_livreur_account(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.link_livreur_account(uuid, uuid) TO authenticated, service_role;

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
