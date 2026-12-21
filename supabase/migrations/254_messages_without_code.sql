-- ============================================================================
-- Migration 254 : refus de commande sans code technique devant le message
--
-- Les anciennes versions de l'appli affichent le message du serveur tel quel : le client
-- lisait « LIVRAISON_INDISPONIBLE: Cette boutique ne propose pas la livraison… » (244) ou
-- « PROPRE_BOUTIQUE: … » (240). Le code est retiré du message ; les écrans reconnaissent
-- le refus à son HINT (delivery_unavailable, own_shop), inchangé.
-- PRIX_MODIFIES et FRAIS_LIVRAISON_MODIFIES gardent leur code : les versions installées
-- s'en servent pour relire le panier, et les anciennes ne peuvent pas recevoir ces refus.
--
-- Seul ce texte change : le corps en place est repris tel quel, droits compris.
-- À appliquer APRÈS la 253. Rejouable.
-- ============================================================================

DO $do$
DECLARE
  f     regprocedure;
  v_def text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.create_boutique_order(jsonb)'::regprocedure,
    'public._assert_not_own_shop(uuid, text)'::regprocedure
  ] LOOP
    v_def := pg_get_functiondef(f);
    EXECUTE replace(replace(v_def, '''LIVRAISON_INDISPONIBLE: ', ''''), '''PROPRE_BOUTIQUE: ', '''');
  END LOOP;
END
$do$;

NOTIFY pgrst, 'reload schema';
