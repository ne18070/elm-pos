-- ============================================================================
-- Migration 231 : un livreur, plusieurs boutiques — étape B
--
-- 1. livreur_my_deliveries() : les livraisons du livreur connecté dans TOUTES ses
--    boutiques, en une lecture. La RLS des commandes ne montre que la boutique active
--    (en-tête x-business-id) : basculer l'en-tête d'une boutique à l'autre pour tout
--    lire donnait des listes vides quand deux chargements se croisaient. Même filtre
--    que la lecture par boutique (204) : commandes attribuées à SES fiches, dans les
--    boutiques dont il est livreur membre, à livrer ou livrées depuis 24 h.
--
-- 2. Rattachement par code (livreur_link_requests) : une boutique saisit le code ELM
--    d'un livreur (« LV-7K3Q9P », 230) ; il est prévenu (push kind 'livreur_link')
--    et accepte ou refuse dans son espace. Rien n'est créé sans son accord : à
--    l'acceptation seulement, il devient membre « livreur » de la boutique
--    (la fiche et le lien au profil suivent par les triggers 204 / 230).
--    Avant l'accord, la boutique ne voit que « Prénom N. » : ni téléphone, ni
--    autres boutiques. 20 demandes par boutique et par 24 h au plus, valables 7 jours.
--
-- Pas de vivier « toutes les commandes d'ELM » : un livreur ne voit que les boutiques
-- auxquelles il est rattaché. L'argent reste par boutique (219 / 229).
--
-- À appliquer APRÈS la 230. Rejouable.
-- ============================================================================

-- ── 1. Livraisons de toutes mes boutiques ──────────────────────────────────
-- Forme d'une ligne : celle de la lecture par boutique (colonnes de `orders`, plus
-- items, payments, livreur {name, phone}, claim {name}) + business_name, currency.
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
                    'livreur', jsonb_build_object('name', l.name, 'phone', l.phone),
                    'claim', (SELECT jsonb_build_object('name', c.name) FROM livreurs c WHERE c.id = o.livreur_claim_id),
                    'items', COALESCE((SELECT jsonb_agg(to_jsonb(i)) FROM order_items i WHERE i.order_id = o.id), '[]'::jsonb),
                    'payments', COALESCE((SELECT jsonb_agg(to_jsonb(p)) FROM payments p WHERE p.order_id = o.id), '[]'::jsonb)
                  ) AS item
          FROM livreurs l
          JOIN business_members bm
            ON bm.business_id = l.business_id AND bm.user_id = v_uid AND bm.role = 'livreur'
          JOIN orders o ON o.livreur_id = l.id AND o.business_id = l.business_id
          JOIN businesses b ON b.id = o.business_id
         WHERE l.user_id = v_uid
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

-- Profil (230) + devise de chaque boutique : les montants s'affichent par boutique
CREATE OR REPLACE FUNCTION public.my_livreur_profile()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_profile livreur_profiles;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM livreur_profiles WHERE user_id = v_uid;
  IF v_profile.id IS NULL THEN
    RETURN NULL;
  END IF;

  RETURN jsonb_build_object(
    'id', v_profile.id,
    'code', v_profile.code,
    'name', v_profile.name,
    'phone', v_profile.phone,
    'businesses', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'currency', COALESCE(b.currency, 'XOF'))
                       ORDER BY b.name)
        FROM livreurs l
        JOIN businesses b ON b.id = l.business_id
       WHERE l.profile_id = v_profile.id AND l.is_active
         AND public._is_livreur_member(l.business_id, v_uid)
    ), '[]'::jsonb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.my_livreur_profile() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_livreur_profile() TO authenticated, service_role;

-- ── 2. Demandes de rattachement ────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.livreur_link_requests (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id   UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  profile_id    UUID NOT NULL REFERENCES public.livreur_profiles(id) ON DELETE CASCADE,
  requested_by  UUID REFERENCES public.users(id) ON DELETE SET NULL,
  status        TEXT NOT NULL DEFAULT 'pending'
                CHECK (status IN ('pending', 'accepted', 'declined', 'cancelled')),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  answered_at   TIMESTAMPTZ
);

-- Une seule demande en attente par (boutique, livreur)
CREATE UNIQUE INDEX IF NOT EXISTS livreur_link_requests_pending_unique
  ON public.livreur_link_requests (business_id, profile_id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS idx_livreur_link_requests_profile
  ON public.livreur_link_requests (profile_id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS idx_livreur_link_requests_business_day
  ON public.livreur_link_requests (business_id, created_at);

-- RLS sans policy : RPC seulement
ALTER TABLE public.livreur_link_requests ENABLE ROW LEVEL SECURITY;
GRANT ALL ON TABLE public.livreur_link_requests TO service_role;

-- « Awa Diop » → « Awa D. » (ce que la boutique voit avant l'accord)
CREATE OR REPLACE FUNCTION public._short_person_name(p_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  v_parts TEXT[];
  v_n INT;
BEGIN
  IF NULLIF(btrim(COALESCE(p_name, '')), '') IS NULL THEN
    RETURN 'Livreur';
  END IF;
  v_parts := regexp_split_to_array(btrim(p_name), '\s+');
  v_n := array_length(v_parts, 1);
  IF v_n = 1 THEN
    RETURN v_parts[1];
  END IF;
  RETURN v_parts[1] || ' ' || upper(left(v_parts[v_n], 1)) || '.';
END;
$$;
REVOKE ALL ON FUNCTION public._short_person_name(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._short_person_name(text) TO authenticated, service_role;

-- Responsable de la boutique (owner / admin / manager), sinon erreur
CREATE OR REPLACE FUNCTION public._assert_livreur_manager(p_business_id UUID)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF COALESCE(public._member_role(p_business_id), '') NOT IN ('owner', 'admin', 'manager') THEN
    RAISE EXCEPTION 'ACCES_REFUSE' USING ERRCODE = '42501';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_livreur_manager(uuid) FROM PUBLIC, anon, authenticated;

-- La boutique demande à rattacher le livreur de ce code. Renvoie la demande
-- (« Prénom N. » seulement). Demande déjà en attente : renvoyée telle quelle.
CREATE OR REPLACE FUNCTION public.request_livreur_link(p_business_id UUID, p_code TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code TEXT := upper(regexp_replace(COALESCE(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  v_profile livreur_profiles;
  v_request livreur_link_requests;
BEGIN
  PERFORM public._assert_livreur_manager(p_business_id);

  -- « lv7k3q9p », « LV-7K3Q9P », « 7K3Q9P » : même code
  IF v_code LIKE 'LV%' AND length(v_code) = 8 THEN
    v_code := substr(v_code, 3);
  END IF;
  IF length(v_code) <> 6 THEN
    RAISE EXCEPTION 'CODE_LIVREUR_INVALIDE' USING ERRCODE = '22023';
  END IF;
  v_code := 'LV-' || v_code;

  -- Limite avant la recherche : on ne devine pas les codes en rafale
  IF (SELECT count(*) FROM livreur_link_requests
       WHERE business_id = p_business_id AND created_at > NOW() - INTERVAL '24 hours') >= 20 THEN
    RAISE EXCEPTION 'TROP_DE_DEMANDES' USING ERRCODE = '54000';
  END IF;

  SELECT * INTO v_profile FROM livreur_profiles WHERE code = v_code;
  IF v_profile.id IS NULL THEN
    RAISE EXCEPTION 'CODE_LIVREUR_INCONNU' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (SELECT 1 FROM business_members
              WHERE business_id = p_business_id AND user_id = v_profile.user_id) THEN
    RAISE EXCEPTION 'DEJA_MEMBRE' USING ERRCODE = '23505';
  END IF;

  SELECT * INTO v_request FROM livreur_link_requests
   WHERE business_id = p_business_id AND profile_id = v_profile.id AND status = 'pending'
     AND created_at > NOW() - INTERVAL '7 days';
  IF v_request.id IS NULL THEN
    -- Demande expirée encore « pending » : fermée avant d'en ouvrir une autre
    UPDATE livreur_link_requests SET status = 'cancelled', answered_at = NOW()
     WHERE business_id = p_business_id AND profile_id = v_profile.id AND status = 'pending';
    INSERT INTO livreur_link_requests (business_id, profile_id, requested_by)
    VALUES (p_business_id, v_profile.id, auth.uid())
    RETURNING * INTO v_request;
  END IF;

  RETURN jsonb_build_object(
    'id', v_request.id,
    'livreur_name', public._short_person_name(v_profile.name),
    'created_at', v_request.created_at
  );
END;
$$;
REVOKE ALL ON FUNCTION public.request_livreur_link(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_livreur_link(uuid, text) TO authenticated, service_role;

-- Demandes en attente de la boutique
CREATE OR REPLACE FUNCTION public.business_livreur_link_requests(p_business_id UUID)
RETURNS TABLE (id UUID, livreur_name TEXT, created_at TIMESTAMPTZ)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public._assert_livreur_manager(p_business_id);
  RETURN QUERY
    SELECT r.id, public._short_person_name(p.name), r.created_at
      FROM livreur_link_requests r
      JOIN livreur_profiles p ON p.id = r.profile_id
     WHERE r.business_id = p_business_id AND r.status = 'pending'
       AND r.created_at > NOW() - INTERVAL '7 days'
     ORDER BY r.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.business_livreur_link_requests(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.business_livreur_link_requests(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.cancel_livreur_link_request(p_request_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_business_id UUID;
BEGIN
  SELECT business_id INTO v_business_id FROM livreur_link_requests WHERE id = p_request_id;
  IF v_business_id IS NULL THEN
    RAISE EXCEPTION 'DEMANDE_INTROUVABLE' USING ERRCODE = 'P0002';
  END IF;
  PERFORM public._assert_livreur_manager(v_business_id);
  UPDATE livreur_link_requests SET status = 'cancelled', answered_at = NOW()
   WHERE id = p_request_id AND status = 'pending';
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_livreur_link_request(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_livreur_link_request(uuid) TO authenticated, service_role;

-- Demandes reçues par le livreur connecté
CREATE OR REPLACE FUNCTION public.my_livreur_link_requests()
RETURNS TABLE (id UUID, business_id UUID, business_name TEXT, business_address TEXT, created_at TIMESTAMPTZ)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT r.id, b.id, b.name, b.address, r.created_at
    FROM livreur_link_requests r
    JOIN livreur_profiles p ON p.id = r.profile_id AND p.user_id = auth.uid()
    JOIN businesses b ON b.id = r.business_id
   WHERE r.status = 'pending'
     AND r.created_at > NOW() - INTERVAL '7 days'
   ORDER BY r.created_at DESC;
$$;
REVOKE ALL ON FUNCTION public.my_livreur_link_requests() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_livreur_link_requests() TO authenticated, service_role;

-- Le livreur accepte (devient livreur de la boutique) ou refuse
CREATE OR REPLACE FUNCTION public.answer_livreur_link_request(p_request_id UUID, p_accept BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_request livreur_link_requests;
  v_profile livreur_profiles;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT r.* INTO v_request
    FROM livreur_link_requests r
    JOIN livreur_profiles p ON p.id = r.profile_id AND p.user_id = v_uid
   WHERE r.id = p_request_id
   FOR UPDATE OF r;
  IF v_request.id IS NULL THEN
    RAISE EXCEPTION 'DEMANDE_INTROUVABLE' USING ERRCODE = 'P0002';
  END IF;
  IF v_request.status <> 'pending' OR v_request.created_at <= NOW() - INTERVAL '7 days' THEN
    RAISE EXCEPTION 'DEMANDE_EXPIREE' USING ERRCODE = '22023';
  END IF;

  IF NOT COALESCE(p_accept, false) THEN
    UPDATE livreur_link_requests SET status = 'declined', answered_at = NOW() WHERE id = v_request.id;
    RETURN;
  END IF;

  -- Déjà membre entre-temps (autre rôle compris) : on ne change jamais un rôle ici
  IF EXISTS (SELECT 1 FROM business_members WHERE business_id = v_request.business_id AND user_id = v_uid) THEN
    UPDATE livreur_link_requests SET status = 'cancelled', answered_at = NOW() WHERE id = v_request.id;
    RAISE EXCEPTION 'DEJA_MEMBRE' USING ERRCODE = '23505';
  END IF;

  -- Fiche + profil : triggers 204 (trg_business_members_livreur) et 230
  INSERT INTO business_members (business_id, user_id, role, invited_by)
  VALUES (v_request.business_id, v_uid, 'livreur', v_request.requested_by);

  -- La fiche créée par la 204 n'a pas de téléphone : celui du profil ELM
  SELECT * INTO v_profile FROM livreur_profiles WHERE id = v_request.profile_id;
  UPDATE livreurs
     SET name  = v_profile.name,
         phone = COALESCE(NULLIF(btrim(phone), ''), v_profile.phone, '')
   WHERE business_id = v_request.business_id AND user_id = v_uid;

  UPDATE livreur_link_requests SET status = 'accepted', answered_at = NOW() WHERE id = v_request.id;
END;
$$;
REVOKE ALL ON FUNCTION public.answer_livreur_link_request(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.answer_livreur_link_request(uuid, boolean) TO authenticated, service_role;

-- ── 3. Alerte au livreur (push 'livreur_link') ─────────────────────────────
-- Téléphones du livreur, toutes boutiques confondues (il n'est pas encore membre
-- de la boutique qui demande)
CREATE OR REPLACE FUNCTION public.livreur_link_recipients(p_request_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'fcm_tokens', COALESCE((
      SELECT jsonb_agg(DISTINCT d.fcm_token)
        FROM livreur_link_requests r
        JOIN livreur_profiles p ON p.id = r.profile_id
        JOIN partner_push_devices d ON d.user_id = p.user_id
       WHERE r.id = p_request_id AND r.status = 'pending'
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.livreur_link_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.livreur_link_recipients(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public._alert_livreur_link_request()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  BEGIN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_link', 'requestId', NEW.id));
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'livreur_link alert: %', SQLERRM;
  END;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._alert_livreur_link_request() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_livreur_link_requests_alert ON public.livreur_link_requests;
CREATE TRIGGER trg_livreur_link_requests_alert
  AFTER INSERT ON public.livreur_link_requests
  FOR EACH ROW EXECUTE FUNCTION public._alert_livreur_link_request();
