-- Migration 205 : alertes push de l'espace partenaire pour les commandes
--
-- Avant : seuls les rendez-vous (migration 186) alertaient la boutique, et l'app
-- n'abonnait le téléphone que si la boutique avait le module Prestations. Une
-- boutique qui vend des produits ne recevait donc AUCUNE notification, même pour
-- une nouvelle commande en ligne.
--
-- Désormais /api/client-push/shop-alert reçoit aussi :
--   · kind 'order'            : nouvelle commande en ligne (orders.source = 'boutique')
--   · kind 'service_order'    : nouvelle demande de prestation (service_orders.source = 'public')
--   · kind 'livreur_assigned' : commande attribuée à un livreur (migration 204) → son téléphone
-- et l'app abonne le téléphone pour toute boutique ouverte dans l'espace partenaire,
-- y compris celles où le compte est livreur.
--
-- Rien à configurer : même URL (client_push_notify_url, …/notify → …/shop-alert)
-- et même secret (client_push_webhook_secret) que la migration 186.

-- ── 1. Un livreur peut abonner son téléphone ───────────────────────────────

CREATE OR REPLACE FUNCTION public.register_partner_push_device(
  p_business_id uuid,
  p_fcm_token   text,
  p_platform    text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_platform NOT IN ('android', 'ios') OR length(coalesce(p_fcm_token, '')) < 20 THEN
    RAISE EXCEPTION 'Appareil invalide';
  END IF;
  IF NOT public._is_client_app_manager(p_business_id, auth.uid())
     AND NOT EXISTS (
       SELECT 1 FROM business_members
        WHERE business_id = p_business_id AND user_id = auth.uid() AND role = 'livreur'
     ) THEN
    RAISE EXCEPTION 'ACCES_REFUSE: réservé à l''équipe de l''établissement';
  END IF;
  -- Un téléphone suit une seule boutique : celle ouverte en dernier
  DELETE FROM partner_push_devices WHERE fcm_token = p_fcm_token AND business_id <> p_business_id;
  INSERT INTO partner_push_devices (user_id, business_id, fcm_token, platform)
  VALUES (auth.uid(), p_business_id, p_fcm_token, p_platform)
  ON CONFLICT (business_id, fcm_token)
  DO UPDATE SET user_id = EXCLUDED.user_id, platform = EXCLUDED.platform, updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.register_partner_push_device(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_partner_push_device(uuid, text, text) TO authenticated, service_role;

-- shop_alert_recipients (186) reste réservé aux responsables (_is_client_app_manager) :
-- le téléphone d'un livreur ne reçoit pas les alertes de la boutique.

-- ── 2. Téléphones d'un livreur (commande attribuée) ────────────────────────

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
        JOIN business_members bm
          ON bm.business_id = l.business_id AND bm.user_id = l.user_id AND bm.role = 'livreur'
        JOIN partner_push_devices d
          ON d.business_id = l.business_id AND d.user_id = l.user_id
       WHERE l.id = p_livreur_id
    ), '[]'::jsonb)
  );
$$;

REVOKE ALL ON FUNCTION public.livreur_alert_recipients(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.livreur_alert_recipients(uuid) TO service_role;

-- ── 3. Envoi (pg_net) ──────────────────────────────────────────────────────

CREATE EXTENSION IF NOT EXISTS pg_net;

-- Appel de /api/client-push/shop-alert. Ne bloque jamais l'écriture d'origine.
CREATE OR REPLACE FUNCTION public._post_shop_alert(p_body jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  SELECT decrypted_secret INTO v_url
    FROM vault.decrypted_secrets WHERE name = 'client_push_notify_url';
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'client_push_webhook_secret';
  IF v_url IS NULL OR v_secret IS NULL THEN
    RETURN;
  END IF;
  PERFORM net.http_post(
    url     := regexp_replace(v_url, '/notify/?$', '/shop-alert'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'X-Webhook-Secret', v_secret),
    body    := p_body
  );
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Alerte boutique ignorée : %', SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public._post_shop_alert(jsonb) FROM PUBLIC, anon, authenticated;

-- Quelqu'un à prévenir dans la boutique (téléphone partenaire ou navigateur) ?
CREATE OR REPLACE FUNCTION public._shop_has_alert_targets(p_business_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM partner_push_devices WHERE business_id = p_business_id)
      OR EXISTS (SELECT 1 FROM push_subscriptions WHERE business_id = p_business_id);
$$;

REVOKE ALL ON FUNCTION public._shop_has_alert_targets(uuid) FROM PUBLIC, anon, authenticated;

-- ── 4. Déclencheurs ────────────────────────────────────────────────────────

-- Nouvelle commande en ligne
CREATE OR REPLACE FUNCTION public._alert_shop_new_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public._shop_has_alert_targets(NEW.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'order', 'orderId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._alert_shop_new_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_shop_alert ON public.orders;
CREATE TRIGGER trg_orders_shop_alert
  AFTER INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.source = 'boutique')
  EXECUTE FUNCTION public._alert_shop_new_order();

-- Nouvelle demande de prestation (formulaire public / app)
CREATE OR REPLACE FUNCTION public._alert_shop_new_service_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public._shop_has_alert_targets(NEW.business_id) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'service_order', 'serviceOrderId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._alert_shop_new_service_order() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_service_orders_shop_alert ON public.service_orders;
CREATE TRIGGER trg_service_orders_shop_alert
  AFTER INSERT ON public.service_orders
  FOR EACH ROW
  WHEN (NEW.source = 'public')
  EXECUTE FUNCTION public._alert_shop_new_service_order();

-- Commande attribuée à un livreur (ou à un autre livreur)
CREATE OR REPLACE FUNCTION public._alert_livreur_assigned()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM livreurs l
      JOIN partner_push_devices d ON d.business_id = l.business_id AND d.user_id = l.user_id
     WHERE l.id = NEW.livreur_id
  ) THEN
    PERFORM public._post_shop_alert(jsonb_build_object('kind', 'livreur_assigned', 'orderId', NEW.id));
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._alert_livreur_assigned() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_orders_livreur_alert ON public.orders;
CREATE TRIGGER trg_orders_livreur_alert
  AFTER UPDATE OF livreur_id ON public.orders
  FOR EACH ROW
  WHEN (NEW.livreur_id IS NOT NULL AND NEW.livreur_id IS DISTINCT FROM OLD.livreur_id)
  EXECUTE FUNCTION public._alert_livreur_assigned();

GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
