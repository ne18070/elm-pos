-- Un numéro = un compte client, même avant la vérification par SMS
--
-- Jusqu'ici seul le numéro VÉRIFIÉ était unique (uq_client_accounts_verified_phone,
-- migration 201) : le numéro saisi à la création (declared_phone) était du texte
-- libre, et chaque réinstallation ou robot de test des stores ouvrait un nouveau
-- compte sur le même numéro (23 comptes sur « 77 123 45 67 »).
--
-- Désormais un compte ne peut ni être créé avec un numéro qu'un AUTRE compte a
-- déjà saisi ou vérifié, ni passer à un tel numéro (hint client_account_phone_exists).
-- Gardé par trigger, comme la surveillance de 201 : client_app_register est le seul
-- écrivain aujourd'hui, mais aucun chemin futur ni version installée n'y échappe.
--
-- Choix assumé (décidé par ELM) : ce refus dit qu'un numéro a déjà un compte ELM,
-- et un compte jamais vérifié garde son numéro tant qu'il existe (réinstallation
-- sans code de secours, numéro saisi par un tiers, numéro recyclé) : le nettoyage
-- se fait depuis le backoffice.
--
-- Les doublons déjà en base restent modifiables tant que leur numéro ne change
-- pas (même règle que trg_clients_phone_guard, migration 234). Message sans code
-- (migration 254) : les versions installées de l'app l'affichent tel quel.

CREATE INDEX IF NOT EXISTS idx_client_accounts_declared_phone
  ON public.client_accounts (public.normalize_phone(declared_phone));

CREATE OR REPLACE FUNCTION public._client_accounts_phone_unique()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone text := public.normalize_phone(NEW.declared_phone);
BEGIN
  IF coalesce(v_phone, '') = '' THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND v_phone IS NOT DISTINCT FROM public.normalize_phone(OLD.declared_phone) THEN
    RETURN NEW;
  END IF;

  -- Deux créations simultanées sur le même numéro : la seconde attend la première
  PERFORM pg_advisory_xact_lock(hashtext('client_account_phone:' || v_phone));

  IF EXISTS (
    SELECT 1 FROM client_accounts a
     WHERE a.id <> NEW.id
       AND (public.normalize_phone(a.declared_phone) = v_phone OR a.verified_phone = v_phone)
  ) THEN
    RAISE EXCEPTION 'Ce numéro est déjà utilisé par un compte client. Si c''est le vôtre, choisissez « J''ai déjà un compte » dans « Mon compte client ».'
      USING ERRCODE = 'check_violation', HINT = 'client_account_phone_exists';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public._client_accounts_phone_unique() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._client_accounts_phone_unique() TO service_role;

DROP TRIGGER IF EXISTS trg_client_accounts_phone_unique ON public.client_accounts;
CREATE TRIGGER trg_client_accounts_phone_unique
  BEFORE INSERT OR UPDATE OF declared_phone ON public.client_accounts
  FOR EACH ROW
  EXECUTE FUNCTION public._client_accounts_phone_unique();
