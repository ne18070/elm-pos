/**
 * Converts any caught error into a user-friendly French message.
 * Never exposes technical details (SQL, Supabase, HTTP codes, etc.).
 */
export function toUserError(err: unknown): string {
  const raw = err instanceof Error ? err.message : String(err);
  const msg = raw.toLowerCase();

  // -- Refus métier du serveur, message déjà rédigé pour l'utilisateur -------
  // complete_order_payment (migration 197) : solde changé depuis l'ouverture
  if (raw.startsWith('MONTANT_SUPERIEUR_AU_RESTE:')) {
    return raw.replace(/^MONTANT_SUPERIEUR_AU_RESTE:\s*/, '');
  }
  // Points de fidélité d'un travail (pay_service_order_with_points, migration 224)
  if (raw.includes('FIDELITE_SOLDE_INSUFFISANT')) {
    return 'Le client n’a plus assez de points. Rien n’a été enregistré : fermez cette fenêtre et recommencez.';
  }
  if (raw.includes('FIDELITE_')) {
    return 'Les points de fidélité ne peuvent pas être utilisés ici. Rien n’a été enregistré.';
  }
  // Circuit de livraison (migration 204) : messages déjà rédigés
  const delivery = raw.match(/(?:ENCAISSER_AVANT_LIVRAISON|ENCAISSER_AVANT_LIVREUR_CLIENT|LIVREUR_CLIENT_PAS_PRET|CODE_LIVREUR_INCONNU|PAIEMENT_AVANT_LIVREUR_CLIENT|ACCES_REFUSE|LIMITE_LIVRAISONS|COMMANDE_DEJA_PRISE|COMMANDE_PLUS_DISPONIBLE|DEPENSE_INVALIDE|DEPENSE_INTROUVABLE|PERIODE_INVALIDE|FRAIS_A_FIXER):\s*(.+)$/);
  if (delivery) {
    const text = delivery[1].trim().replace(/\.$/, '');
    return text.charAt(0).toUpperCase() + text.slice(1) + '.';
  }

  // Hôtel : chambre déjà prise (code gardé pour l'API v1, migration 270)
  if (raw.includes('ROOM_UNAVAILABLE')) {
    return 'Cette chambre est déjà réservée sur cette période. Changez la chambre ou les dates.';
  }

  // Base clients : un numéro = un client (migration 234)
  const clientExists = raw.match(/CLIENT_EXISTE:\s*(.+)$/);
  if (clientExists) {
    const text = clientExists[1].trim().replace(/\.$/, '');
    return text.charAt(0).toUpperCase() + text.slice(1) + '. Ouvrez sa fiche pour la modifier.';
  }

  // Un numéro = un livreur (migration 235)
  const livreurExists = raw.match(/LIVREUR_EXISTE:\s*(.+)$/);
  if (livreurExists) {
    const text = livreurExists[1].trim().replace(/\.$/, '');
    return text.charAt(0).toUpperCase() + text.slice(1) + '. Modifiez ou réactivez sa fiche.';
  }

  // Rattachement d'un livreur par son code ELM (migration 231)
  const livreurLink: Record<string, string> = {
    CODE_LIVREUR_INVALIDE: 'Code livreur incomplet : il a 6 caractères après « LV- » (exemple : LV-7K3Q9P).',
    CODE_LIVREUR_INCONNU: 'Aucun livreur avec ce code. Vérifiez-le avec le livreur.',
    TROP_DE_DEMANDES: 'Trop de demandes aujourd’hui. Réessayez demain.',
    DEJA_MEMBRE: 'Ce compte fait déjà partie de l’équipe de cette boutique.',
    DEMANDE_INTROUVABLE: 'Cette demande n’existe plus.',
    DEMANDE_EXPIREE: 'Cette demande a expiré ou a déjà été traitée.',
  };
  for (const [code, text] of Object.entries(livreurLink)) {
    if (raw.includes(code)) return text;
  }

  // -- Réseau / connectivité -------------------------------------------------
  if (msg.includes('failed to fetch') || msg.includes('networkerror') ||
      msg.includes('network request failed') || msg.includes('load failed')) {
    return 'Erreur de connexion. Vérifiez votre réseau et réessayez.';
  }
  if (msg.includes('timeout') || msg.includes('timed out') || msg.includes('aborted')) {
    return 'La requête a pris trop de temps. Réessayez.';
  }

  // -- Base de données -------------------------------------------------------
  if (msg.includes('duplicate key') || msg.includes('unique constraint') ||
      msg.includes('already exists')) {
    return 'Cet élément existe déjà.';
  }
  if (msg.includes('permission denied') || msg.includes('row-level security') ||
      msg.includes('unauthorized') || msg.includes('403')) {
    return "Vous n'avez pas les droits nécessaires pour cette action.";
  }
  if (msg.includes('foreign key') || msg.includes('still referenced') ||
      msg.includes('referenced') ||
      (msg.includes('violates') && !msg.includes('row-level security'))) {
    return 'Impossible de supprimer : cet élément est utilisé ailleurs.';
  }
  if (msg.includes('not found') || msg.includes('no rows')) {
    return 'Élément introuvable.';
  }
  if (msg.includes('session_not_found') || msg.includes('session from session_id') ||
      msg.includes('jwt') || msg.includes('token') || msg.includes('session expired') ||
      msg.includes('invalid token') || msg.includes('401')) {
    return 'Session expirée. Veuillez vous reconnecter.';
  }

  // -- Stockage / fichiers ---------------------------------------------------
  if (msg.includes('storage') || msg.includes('upload') || msg.includes('file')) {
    return "Erreur lors de l'envoi du fichier. Vérifiez le format et la taille.";
  }

  // -- Validation ------------------------------------------------------------
  if (msg.includes('invalid') && (msg.includes('email') || msg.includes('password'))) {
    return 'Email ou mot de passe invalide.';
  }
  if (msg.includes('too many requests') || msg.includes('rate limit')) {
    return 'Trop de tentatives. Attendez quelques instants avant de réessayer.';
  }

  // -- Erreurs JavaScript brutes ---------------------------------------------
  if (msg.includes('cannot read') || msg.includes('is not a function') ||
      msg.includes('undefined') || msg.includes('null') ||
      msg.includes('typeerror') || msg.includes('referenceerror')) {
    return 'Une erreur inattendue s\'est produite.';
  }

  // -- Message applicatif déjà propre (court, sans jargon technique) ---------
  if (raw.length < 120 && !msg.includes('supabase') && !msg.includes('http') &&
      !msg.includes('sql') && !msg.includes('fetch') && !msg.includes('socket') &&
      !msg.includes('electron') && !msg.includes('ipc') && !msg.includes('error:')) {
    return raw;
  }

  return 'Une erreur inattendue s\'est produite.';
}
