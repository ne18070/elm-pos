-- ============================================================================
-- Migration 243 : dépenses « Impôts / Taxes » en 647, corrections des livreurs au journal
--
-- 1. La dépense « Impôts / Taxes » débitait 444 (dette envers l'État, classe 4) : elle
--    n'apparaissait ni dans « Dépenses » (web, app), ni dans le total du tableau de bord,
--    ni dans le compte de résultat, et ne pouvait pas être supprimée (tout cela lit les
--    débits 6xx). La 113 l'avait déjà passée en 647, le modèle web puis la 236 l'ont
--    remise en 444. Elle débite désormais 647 « Impôts et taxes ».
--    Les dépenses déjà enregistrées passent en 647 : seules les lignes au libellé du
--    modèle de dépense (« État —impôts et taxes divers », écrit uniquement par lui),
--    débitées, dans une écriture manuelle à deux lignes. Une écriture saisie à la main
--    sur 444 (paiement d'une dette fiscale) porte le libellé du plan comptable et
--    n'est pas touchée.
--
-- 2. Livreurs : une correction (`corrected`, argent retiré du compte du livreur sans
--    être reçu) n'allait pas au journal. L'encaissement du livreur avait débité 571
--    (caisse + argent tenu par les livreurs) : 571 restait trop haut pour toujours.
--    Elle passe désormais en charge : D 658 « Charges diverses » / C 571, au jour de
--    la correction (corrections passées comprises, à la prochaine synchronisation).
--
-- À appliquer APRÈS la 242. Rejouable.
-- ============================================================================

-- ── 1. Impôts / Taxes ───────────────────────────────────────────────────────
INSERT INTO public.accounts (business_id, code, name, class, nature, balance_type, is_default, is_active)
SELECT NULL, '647', 'Impôts et taxes', 6, 'charge', 'debit', TRUE, TRUE
WHERE NOT EXISTS (SELECT 1 FROM public.accounts WHERE code = '647' AND business_id IS NULL);

-- Même table que la 236, « impots » en 647
CREATE OR REPLACE FUNCTION public._expense_category(p_category TEXT)
RETURNS TABLE (label TEXT, debit_code TEXT, debit_name TEXT, default_credit TEXT)
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT c.label, c.debit_code, c.debit_name, c.default_credit
    FROM (VALUES
      ('loyer',           'Loyer',                  '613', 'Loyers et charges locatives',  '571'),
      ('salaire',         'Salaires',               '641', 'Rémunérations du personnel',   '571'),
      ('cs',              'Charges sociales',       '646', 'Charges sociales',             '571'),
      ('transport',       'Transport',              '611', 'Transports sur achats',        '571'),
      ('telephone',       'Téléphone / Internet',   '625', 'Frais de télécommunications',  '571'),
      ('publicite',       'Publicité',              '621', 'Publicité, publications',      '571'),
      ('frais_banque',    'Frais bancaires',        '631', 'Frais bancaires',              '521'),
      ('impots',          'Impôts / Taxes',         '647', 'Impôts et taxes',              '571'),
      ('fournitures',     'Fournitures',            '604', 'Achats de fournitures',        '571'),
      ('eau_electricite', 'Eau / Électricité',      '626', 'Eau, gaz, électricité',        '571'),
      ('entretien',       'Entretien / Réparation', '615', 'Entretien et réparations',     '571'),
      ('autre',           'Autre dépense',          '628', 'Divers services extérieurs',   '571')
    ) AS c(id, label, debit_code, debit_name, default_credit)
   WHERE c.id = p_category;
$$;
REVOKE ALL ON FUNCTION public._expense_category(TEXT) FROM PUBLIC, anon, authenticated;

-- Dépenses déjà enregistrées en 444
UPDATE public.journal_lines jl
   SET account_code = '647', account_name = 'Impôts et taxes'
  FROM public.journal_entries je
 WHERE je.id = jl.entry_id
   AND je.source = 'manual'
   AND jl.account_code = '444'
   AND jl.account_name = 'État —impôts et taxes divers'
   AND jl.debit > 0 AND jl.credit = 0
   AND (SELECT COUNT(*) FROM public.journal_lines x WHERE x.entry_id = je.id) = 2;

-- ── 2. Corrections des livreurs ─────────────────────────────────────────────
INSERT INTO public.accounts (business_id, code, name, class, nature, balance_type, is_default, is_active)
SELECT NULL, '658', 'Charges diverses', 6, 'charge', 'debit', TRUE, TRUE
WHERE NOT EXISTS (SELECT 1 FROM public.accounts WHERE code = '658' AND business_id IS NULL);

-- Corps 229 + kind 'corrected'
CREATE OR REPLACE FUNCTION public.sync_livreurs_accounting(p_business_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  PERFORM public._assert_order_access(p_business_id);
  PERFORM pg_advisory_xact_lock(hashtext('sync_livreurs_accounting'), hashtext(p_business_id::text));

  WITH todo AS (
    SELECT e.uid, e.kind, e.amount, e.created_at::date AS entry_date, split_part(e.order_label, ' · ', 1) AS ref,
           e.order_label, NULLIF(btrim(e.note), '') AS note, COALESCE(l.name, 'livreur') AS livreur
      FROM livreur_cash_entries e
      LEFT JOIN livreurs l ON l.id = e.livreur_id
     WHERE e.business_id = p_business_id
       AND (e.kind IN ('fee', 'corrected') OR (e.kind = 'paid' AND e.method = 'mobile_money'))
       AND e.amount <> 0
       AND NOT EXISTS (SELECT 1 FROM journal_entries je
                        WHERE je.business_id = p_business_id AND je.source = 'livreur' AND je.source_id = e.uid)
  ), entries AS (
    INSERT INTO journal_entries (business_id, entry_date, reference, description, source, source_id, created_by)
    SELECT p_business_id, entry_date, nullif(ref, ''),
           CASE kind
             WHEN 'fee'       THEN 'Frais de livraison gardés par ' || livreur || COALESCE(' – ' || order_label, '')
             WHEN 'corrected' THEN 'Retiré du compte de ' || livreur || ' sans argent reçu' || COALESCE(' – ' || note, '')
             ELSE 'Payé en mobile money à ' || livreur || ' (livreur)' END,
           'livreur', uid, auth.uid()
      FROM todo
    RETURNING id, source_id
  ), lines AS (
    INSERT INTO journal_lines (entry_id, account_code, account_name, debit, credit)
    SELECT en.id, x.code, x.name, GREATEST(x.amount, 0), GREATEST(-x.amount, 0)
      FROM entries en
      JOIN todo t ON t.uid = en.source_id
      CROSS JOIN LATERAL (VALUES
        ('fee',       '612', 'Transports sur ventes',  t.amount),
        ('fee',       '571', 'Caisse',                -t.amount),
        ('corrected', '658', 'Charges diverses',       t.amount),
        ('corrected', '571', 'Caisse',                -t.amount),
        ('paid',      '571', 'Caisse',                 t.amount),
        ('paid',      '576', 'Mobile Money',          -t.amount)) AS x(kind, code, name, amount)
     WHERE x.kind = t.kind
  )
  SELECT COUNT(*) INTO v_count FROM entries;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.sync_livreurs_accounting(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sync_livreurs_accounting(uuid) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
