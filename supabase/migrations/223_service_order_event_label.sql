-- Migration 223 : « Ordre de travail créé » devient « Demande enregistrée » dans le suivi
--
-- Ce libellé est écrit en base et affiché tel quel au client (page de suivi et app, y compris
-- les versions déjà installées) ; beaucoup ne comprennent pas « ordre de travail ».
-- Rejouable, sans ordre imposé avec le déploiement.

-- Corps de la 058, seul le libellé de création change
CREATE OR REPLACE FUNCTION public.log_service_order_event()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO service_order_events(service_order_id, business_id, event_type, label)
    VALUES (NEW.id, NEW.business_id, 'created', 'Demande enregistrée');

  ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM NEW.status THEN
    INSERT INTO service_order_events(service_order_id, business_id, event_type, label)
    VALUES (
      NEW.id,
      NEW.business_id,
      'status_change',
      CASE NEW.status
        WHEN 'en_cours' THEN 'Prise en charge'
        WHEN 'pause'    THEN 'Mis en pause'
        WHEN 'termine'  THEN 'Travaux terminés'
        WHEN 'paye'     THEN 'Paiement reçu'
        WHEN 'annule'   THEN 'Annulé'
        ELSE NEW.status
      END
    );
  END IF;

  RETURN NEW;
END;
$$;

UPDATE public.service_order_events
   SET label = 'Demande enregistrée'
 WHERE event_type = 'created' AND label = 'Ordre de travail créé';
