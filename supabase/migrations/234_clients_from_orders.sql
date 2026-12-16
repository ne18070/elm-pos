-- ============================================================================
-- Migration 234 : base clients constituée par les commandes reçues
--
-- 1. Un numéro = un client par établissement. clients.phone_normalized
--    (= public.normalize_phone(phone), tenu par trigger) ; une NOUVELLE fiche, ou une
--    fiche dont on change le numéro, est refusée si ce numéro est déjà celui d'un
--    autre client (CLIENT_EXISTE, hint client_phone_exists). Les doublons déjà en base
--    restent modifiables tant qu'on ne touche pas à leur numéro.
--
-- 2. Chaque commande (caisse, boutique en ligne, WhatsApp, API…) et chaque travail
--    de l'atelier avec un numéro alimente la base : client connu → rien ne change
--    (ni nom ni adresse : la fiche reste celle de la boutique), inconnu → créé avec
--    le nom, le numéro et l'adresse de livraison de la commande. Ne bloque JAMAIS
--    une vente (erreurs → RAISE WARNING).
--
-- 3. Rattrapage : les clients des commandes et travaux déjà reçus sont créés
--    (nom de la commande la plus récente).
--
-- À appliquer APRÈS la 233. Rejouable.
-- ============================================================================

-- ── 1. Numéro normalisé ─────────────────────────────────────────────────────
ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS phone_normalized TEXT;

UPDATE public.clients
   SET phone_normalized = public.normalize_phone(phone)
 WHERE phone_normalized IS DISTINCT FROM public.normalize_phone(phone);

CREATE INDEX IF NOT EXISTS clients_business_phone_idx
  ON public.clients (business_id, phone_normalized) WHERE phone_normalized IS NOT NULL;

CREATE OR REPLACE FUNCTION public._clients_phone_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_other TEXT;
BEGIN
  NEW.phone_normalized := public.normalize_phone(NEW.phone);
  IF NEW.phone_normalized IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE'
     AND NEW.phone_normalized IS NOT DISTINCT FROM OLD.phone_normalized
     AND NEW.business_id = OLD.business_id THEN
    RETURN NEW;   -- numéro inchangé : un ancien doublon reste modifiable
  END IF;

  -- Deux créations simultanées du même numéro (deux commandes en même temps)
  PERFORM pg_advisory_xact_lock(hashtext('clients:' || NEW.business_id || ':' || NEW.phone_normalized));

  SELECT c.name INTO v_other
    FROM public.clients c
   WHERE c.business_id = NEW.business_id
     AND c.phone_normalized = NEW.phone_normalized
     AND c.id <> NEW.id
   LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'CLIENT_EXISTE: ce numéro est déjà celui de « % »', v_other
      USING ERRCODE = '23505', HINT = 'client_phone_exists';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_clients_phone_guard ON public.clients;
CREATE TRIGGER trg_clients_phone_guard
  BEFORE INSERT OR UPDATE OF phone, business_id ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public._clients_phone_guard();

-- ── 2. Alimentation par les commandes et les travaux ────────────────────────
-- Crée le client s'il n'existe pas. Ne lève jamais : une vente passe avant la fiche.
CREATE OR REPLACE FUNCTION public._client_from_contact(
  p_business_id UUID,
  p_name        TEXT,
  p_phone       TEXT,
  p_address     TEXT
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone TEXT := public.normalize_phone(p_phone);
BEGIN
  IF p_business_id IS NULL OR v_phone IS NULL OR length(v_phone) < 7 THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('clients:' || p_business_id || ':' || v_phone));
  IF EXISTS (
    SELECT 1 FROM public.clients
     WHERE business_id = p_business_id AND phone_normalized = v_phone
  ) THEN
    RETURN;   -- déjà dans la base : on passe
  END IF;
  INSERT INTO public.clients (business_id, name, phone, address)
  VALUES (
    p_business_id,
    COALESCE(NULLIF(btrim(p_name), ''), btrim(p_phone)),
    btrim(p_phone),
    NULLIF(btrim(p_address), '')
  );
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Fiche client non créée : %', SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public._client_from_contact(UUID, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._orders_feed_clients()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND public.normalize_phone(NEW.customer_phone) IS NOT DISTINCT FROM public.normalize_phone(OLD.customer_phone) THEN
    RETURN NULL;
  END IF;
  PERFORM public._client_from_contact(NEW.business_id, NEW.customer_name, NEW.customer_phone, NEW.delivery_address);
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_orders_feed_clients ON public.orders;
CREATE TRIGGER trg_orders_feed_clients
  AFTER INSERT OR UPDATE OF customer_phone ON public.orders
  FOR EACH ROW EXECUTE FUNCTION public._orders_feed_clients();

CREATE OR REPLACE FUNCTION public._service_orders_feed_clients()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND public.normalize_phone(NEW.client_phone) IS NOT DISTINCT FROM public.normalize_phone(OLD.client_phone) THEN
    RETURN NULL;
  END IF;
  PERFORM public._client_from_contact(NEW.business_id, NEW.client_name, NEW.client_phone, NULL);
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_service_orders_feed_clients ON public.service_orders;
CREATE TRIGGER trg_service_orders_feed_clients
  AFTER INSERT OR UPDATE OF client_phone ON public.service_orders
  FOR EACH ROW EXECUTE FUNCTION public._service_orders_feed_clients();

-- ── 3. Rattrapage des commandes et travaux déjà reçus ───────────────────────
-- Garde-fou désactivé le temps du rattrapage : il prend un verrou consultatif par
-- numéro, gardé jusqu'à la fin de la transaction ; sur des milliers de clients la
-- table des verrous déborde (out of shared memory) et toute la migration échoue.
-- Inutile ici : DISTINCT ON + NOT EXISTS n'insèrent jamais de doublon, et la
-- migration est appliquée seule. phone_normalized est donc rempli directement.
-- Bloc DO : désactivation, rattrapage et réactivation réussissent ou échouent
-- ensemble — même exécuté instruction par instruction, le garde-fou ne peut pas
-- rester désactivé après une erreur.
DO $backfill$
BEGIN
ALTER TABLE public.clients DISABLE TRIGGER trg_clients_phone_guard;

INSERT INTO public.clients (business_id, name, phone, address, phone_normalized)
SELECT DISTINCT ON (s.business_id, s.phone_key)
       s.business_id,
       COALESCE(NULLIF(btrim(s.name), ''), btrim(s.phone)),
       btrim(s.phone),
       NULLIF(btrim(s.address), ''),
       s.phone_key
  FROM (
    SELECT o.business_id, o.customer_name AS name, o.customer_phone AS phone,
           o.delivery_address AS address, o.created_at,
           public.normalize_phone(o.customer_phone) AS phone_key
      FROM public.orders o
    UNION ALL
    SELECT so.business_id, so.client_name, so.client_phone, NULL, so.created_at,
           public.normalize_phone(so.client_phone)
      FROM public.service_orders so
  ) s
 WHERE s.phone_key IS NOT NULL
   AND length(s.phone_key) >= 7
   AND NOT EXISTS (
     SELECT 1 FROM public.clients c
      WHERE c.business_id = s.business_id AND c.phone_normalized = s.phone_key
   )
 ORDER BY s.business_id, s.phone_key,
          (NULLIF(btrim(s.name), '') IS NULL),   -- une commande avec un nom d'abord
          s.created_at DESC;

ALTER TABLE public.clients ENABLE TRIGGER trg_clients_phone_guard;
END;
$backfill$;
