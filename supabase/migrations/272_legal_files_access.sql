-- ============================================================================
-- Migration 272 : fichiers des dossiers juridiques réservés à leur cabinet
--
--   * Bucket dossier-files : créé public, avec des règles ouvertes à tout compte connecté
--     (les règles par cabinet de la 087 n'y étaient pas). Il devient privé (les écrans
--     ouvrent déjà les fichiers par une adresse signée d'une heure) et chaque équipe
--     n'atteint que les fichiers de ses dossiers.
--     Chemin : <boutique>/<dossier>/<fichier>.
--   * Suppression : propriétaire, admin, gérant, ou celui qui a déposé le fichier (même
--     règle que dossier_fichiers_delete).
--   * Dépôt par le client (/upload/<jeton>) : route serveur /api/public/dossiers/<jeton>.
--   * Lien de suivi d'un dossier : seulement ce que la page affiche (l'adversaire, le
--     juge et la description partaient avec).
--   * Espace utilisé : compté aussi quand un employé dépose un fichier (la mise à jour de
--     businesses lui était refusée sans erreur).
--
-- Rejouable.
-- ============================================================================

-- ─── 1. Fichiers ──────────────────────────────────────────────────────────────

UPDATE storage.buckets
   SET public = false, file_size_limit = 52428800  -- 50 Mo, comme dans l'écran
 WHERE id = 'dossier-files';

-- L'appelant fait partie du cabinet du fichier, et le dossier est bien à ce cabinet.
-- p_manage : il doit en plus être propriétaire, admin ou gérant.
CREATE OR REPLACE FUNCTION public._can_access_dossier_file(p_name text, p_manage boolean DEFAULT false)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.dossiers d
    WHERE d.business_id::text = split_part(p_name, '/', 1)
      AND d.id::text          = split_part(p_name, '/', 2)
      AND (EXISTS (SELECT 1 FROM public.businesses b
                   WHERE b.id = d.business_id AND b.owner_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.business_members m
                   WHERE m.business_id = d.business_id AND m.user_id = auth.uid()
                     AND (NOT p_manage OR m.role IN ('owner', 'admin', 'manager'))))
  );
$$;

REVOKE ALL     ON FUNCTION public._can_access_dossier_file(text, boolean) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public._can_access_dossier_file(text, boolean) TO authenticated, service_role;

DROP POLICY IF EXISTS "Allow authenticated reads"   ON storage.objects;  -- ces trois-là : dossier-files seulement
DROP POLICY IF EXISTS "Allow authenticated uploads" ON storage.objects;
DROP POLICY IF EXISTS "Allow authenticated deletes" ON storage.objects;
DROP POLICY IF EXISTS "dossier_files_select"        ON storage.objects;
DROP POLICY IF EXISTS "dossier_files_insert"        ON storage.objects;
DROP POLICY IF EXISTS "dossier_files_delete"        ON storage.objects;

CREATE POLICY "dossier_files_select" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'dossier-files' AND public._can_access_dossier_file(name));

CREATE POLICY "dossier_files_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'dossier-files' AND public._can_access_dossier_file(name));

CREATE POLICY "dossier_files_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'dossier-files'
         AND (public._can_access_dossier_file(name, true)
              OR (owner_id = auth.uid()::text AND public._can_access_dossier_file(name))));

-- ─── 2. Espace utilisé (dossier_fichiers, staff_documents) ────────────────────

ALTER FUNCTION public.update_storage_used() SECURITY DEFINER SET search_path = public;
REVOKE EXECUTE ON FUNCTION public.update_storage_used() FROM PUBLIC, anon, authenticated;

-- ─── 3. Lien de suivi : du dossier, seulement ce que la page affiche ──────────

CREATE OR REPLACE FUNCTION public.get_public_tracking(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_token  record;
  v_result jsonb;
BEGIN
  SELECT service_order_id, dossier_id, instance_id, expires_at
  INTO v_token
  FROM client_tracking_tokens
  WHERE token = p_token
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'invalid_token');
  END IF;

  IF v_token.expires_at < now() THEN
    RETURN jsonb_build_object('error', 'expired_token');
  END IF;

  -- ── Cas Ordre de service ─────────────────────────────────
  IF v_token.service_order_id IS NOT NULL THEN
    SELECT jsonb_build_object(
      'type',     'service',
      'business', jsonb_build_object(
        'name',     b.name,
        'logo_url', b.logo_url,
        'phone',    b.phone,
        'address',  b.address
      ),
      'service', to_jsonb(so) || jsonb_build_object(
        'items', COALESCE(
          (SELECT jsonb_agg(to_jsonb(i) ORDER BY i.id)
           FROM service_order_items i WHERE i.order_id = so.id),
          '[]'::jsonb
        )
      ),
      'events', COALESCE(
        (SELECT jsonb_agg(
           jsonb_build_object(
             'id',         e.id,
             'event_type', e.event_type,
             'label',      e.label,
             'actor_name', e.actor_name,
             'created_at', e.created_at
           ) ORDER BY e.created_at
         )
         FROM service_order_events e
         WHERE e.service_order_id = so.id),
        '[]'::jsonb
      ),
      'instance', CASE
        WHEN v_token.instance_id IS NOT NULL THEN
          (SELECT to_jsonb(wi) FROM workflow_instances wi WHERE wi.id = v_token.instance_id)
        ELSE NULL
      END
    )
    INTO v_result
    FROM service_orders so
    JOIN businesses b ON b.id = so.business_id
    WHERE so.id = v_token.service_order_id;

  -- ── Cas Dossier ─────────────────────────────────────────
  ELSIF v_token.dossier_id IS NOT NULL THEN
    SELECT jsonb_build_object(
      'type',     'dossier',
      'business', jsonb_build_object(
        'name',     b.name,
        'logo_url', b.logo_url,
        'phone',    b.phone,
        'address',  b.address
      ),
      'dossier', jsonb_build_object(
        'reference',      d.reference,
        'client_name',    d.client_name,
        'type_affaire',   d.type_affaire,
        'status',         d.status,
        'date_ouverture', d.date_ouverture,
        'created_at',     d.created_at,
        'updated_at',     d.updated_at
      ),
      'events',  '[]'::jsonb,
      'instance', CASE
        WHEN v_token.instance_id IS NOT NULL THEN
          (SELECT to_jsonb(wi) FROM workflow_instances wi WHERE wi.id = v_token.instance_id)
        ELSE NULL
      END
    )
    INTO v_result
    FROM dossiers d
    JOIN businesses b ON b.id = d.business_id
    WHERE d.id = v_token.dossier_id;

  ELSE
    RETURN jsonb_build_object('error', 'no_data');
  END IF;

  RETURN COALESCE(v_result, jsonb_build_object('error', 'not_found'));
END;
$function$;

GRANT EXECUTE ON FUNCTION public.get_public_tracking(text) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
