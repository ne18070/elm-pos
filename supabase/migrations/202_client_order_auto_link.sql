-- ============================================================================
-- Migration 202 : liaison automatique à la boutique, pour un client au numéro
-- VÉRIFIÉ, dès sa première commande, demande de service ou de rendez-vous
--
-- Jusqu'ici une boutique n'était liée au compte client que par le scan du
-- « code client » au comptoir (ou un code d'invitation) : c'est elle qui
-- vérifiait que le numéro était bien celui du client. Depuis la migration 201,
-- le client prouve son numéro par SMS / WhatsApp. La preuve est donc faite :
-- après une commande (vitrine), une demande de service (ordre de travail créé
-- par create_public_service_order) ou une demande de rendez-vous passée dans
-- l'app avec ce numéro, l'app appelle client_app_link_after_request et la
-- boutique est liée au compte (achats, services, fidélité de ce numéro chez
-- elle dans « Mon espace »). Scan et codes d'invitation sont retirés de l'app.
--
-- Conditions (sinon {linked: false, reason}) :
--   · numéro vérifié depuis moins de 180 jours (règle de la migration 201) ;
--   · compte hors surveillance (récupéré par SMS il y a moins de 14 jours) :
--     un téléphone peut-être volé n'étend pas le compte à de nouvelles boutiques ;
--   · élément créé il y a moins d'une heure, désigné par son jeton (connu du
--     téléphone qui vient de le créer), avec CE numéro vérifié ;
--   · pas de liaison que le client a lui-même déliée : son choix est respecté.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.client_app_link_after_request(
  p_secret text,
  p_kind   text,
  p_token  text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device   uuid := public._client_app_device_id(p_secret);
  v_account  client_accounts;
  v_token    text := trim(coalesce(p_token, ''));
  v_uuid     boolean := v_token ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_business uuid;
  v_ref      uuid;
  v_phone    text;
  v_created  timestamptz;
  v_link     client_app_links;
BEGIN
  IF p_kind NOT IN ('order', 'service', 'appointment') THEN
    RAISE EXCEPTION 'Type invalide';
  END IF;

  SELECT a.* INTO v_account
    FROM client_app_devices d JOIN client_accounts a ON a.id = d.account_id
   WHERE d.id = v_device;

  IF v_account.verified_phone IS NULL
     OR v_account.phone_verified_at < now() - INTERVAL '180 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_verified');
  END IF;
  IF v_account.sms_recovered_at > now() - INTERVAL '14 days' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'under_watch');
  END IF;

  -- Jeton → boutique, numéro, date de création. Cast en uuid seulement après
  -- le test du format (instructions séparées : ordre garanti)
  IF p_kind = 'service' THEN
    SELECT so.id, so.business_id, so.client_phone, so.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM client_tracking_tokens t JOIN service_orders so ON so.id = t.service_order_id
     WHERE t.token = v_token;
  ELSIF NOT v_uuid THEN
    v_ref := NULL;
  ELSIF p_kind = 'order' THEN
    SELECT o.id, o.business_id, o.customer_phone, o.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM orders o
     WHERE o.payment_token = v_token::uuid AND o.source = 'boutique';
  ELSE
    SELECT ap.id, ap.business_id, ap.client_phone, ap.created_at
      INTO v_ref, v_business, v_phone, v_created
      FROM appointments ap
     WHERE ap.token = v_token::uuid;
  END IF;

  IF v_ref IS NULL THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'not_found');
  END IF;
  IF v_created < now() - INTERVAL '1 hour' THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'too_old');
  END IF;
  v_phone := public.normalize_phone(v_phone);
  IF v_phone IS DISTINCT FROM v_account.verified_phone THEN
    RETURN jsonb_build_object('linked', false, 'reason', 'phone_mismatch');
  END IF;

  SELECT * INTO v_link FROM client_app_links
   WHERE account_id = v_account.id
     AND business_id = v_business
     AND phone_normalized = v_phone
   FOR UPDATE;
  IF v_link.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'linked', v_link.unlinked_at IS NULL,
      'reason', CASE WHEN v_link.unlinked_at IS NULL THEN 'already_linked' ELSE 'unlinked_by_client' END,
      'link_id', v_link.id
    );
  END IF;

  INSERT INTO client_app_links (account_id, device_id, business_id, phone_normalized, linked_by)
  VALUES (v_account.id, v_device, v_business, v_phone, NULL)
  ON CONFLICT (account_id, business_id, phone_normalized) DO NOTHING
  RETURNING * INTO v_link;
  IF v_link.id IS NULL THEN
    -- Créée entre-temps (double appel) : déjà liée
    RETURN jsonb_build_object('linked', true, 'reason', 'already_linked');
  END IF;

  INSERT INTO activity_logs (business_id, user_id, action, entity_type, entity_id, metadata)
  VALUES (v_business, NULL, 'client_app.linked', 'client_app_link', v_link.id,
          jsonb_build_object('client_name', v_account.display_name, 'phone', v_phone,
                             'method', 'verified_' || p_kind, 'ref_id', v_ref,
                             'source', 'elm_boutique_app'));

  RETURN jsonb_build_object(
    'linked', true,
    'new', true,
    'link_id', v_link.id,
    'business_name', (SELECT name FROM businesses WHERE id = v_business)
  );
END;
$$;

-- Nom de la première version (commandes seulement)
CREATE OR REPLACE FUNCTION public.client_app_link_after_order(p_secret text, p_order_token text)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.client_app_link_after_request(p_secret, 'order', p_order_token);
$$;

GRANT EXECUTE ON FUNCTION public.client_app_link_after_request(text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.client_app_link_after_order(text, text)         TO anon, authenticated, service_role;
