/**
 * Résumé du matin des boutiques (migration 260) : texte du push envoyé par
 * /api/client-push/shop-alert (kind 'morning_summary'). Les chiffres viennent de
 * `morning_summary_payload` ; ce fichier ne fait que les mettre en mots.
 *
 * Chemin ouvert au toucher : « À la une » s'il y a un produit ou une prestation à
 * partager (la raison d'agir ce matin), sinon ce qui attend la boutique.
 *
 * Liens compris par les versions DÉJÀ INSTALLÉES (1.3.0, iOS en attente de
 * validation) comme par les nouvelles — voir morningLinks :
 * - « À la une » = lien direct du produit / de la prestation (`/boutique/<id>?produit=`)
 *   + `a_la_une=1`. 1.3.0 ouvre la fiche, qui a « Partager » ; les nouvelles versions
 *   ouvrent la carte « À la une » de l'espace partenaire.
 * - Conseils = `/partenaire/livraisons?business=<id>&ecran=<écran>`. 1.3.0 ouvre alors
 *   l'espace sur la boutique SANS changer d'onglet (un chemin inconnu y vaut « rendez-vous » :
 *   il débloquerait la navigation d'une boutique en mise en route et ouvrirait Atelier) ;
 *   les nouvelles versions lisent `ecran`. Les textes disent donc où agir.
 *
 * Boutique sans vente depuis 14 jours : `tip` (choisi par _morning_tip, migration 260)
 * remplace « À la une » par UNE action concrète, et le toucher ouvre l'écran où
 * la faire.
 */

export type MorningSummary = {
  business_id: string;
  business_name: string;
  currency: string;
  day: string;        // AAAA-MM-JJ, jour local de la boutique
  yesterday: string;  // AAAA-MM-JJ
  sales_total: number;
  sales_count: number;
  last_week_total: number;
  orders_todo: number;
  appointments_todo: number;
  reviews_todo: number;
  problems_todo: number;
  /** « À la une » : produit ou prestation à partager en statut aujourd'hui */
  pick: { kind: 'product' | 'service'; id: string; name: string } | null;
  tip?: MorningTip | null;
};

export type MorningTip =
  | 'first_offer' | 'add_phone' | 'add_photo' | 'invite_clients' | 'share_pick' | 'share_shop';

export type MorningSummaryText = { title: string; body: string; appPath: string };

function plural(n: number, one: string, many: string): string {
  return `${n} ${n > 1 ? many : one}`;
}

export function formatAmount(amount: number, currency: string): string {
  return new Intl.NumberFormat('fr-FR', {
    style: 'currency', currency: currency || 'XOF', maximumFractionDigits: 0,
  }).format(amount);
}

/** « mardi » pour 2026-12-22 */
function weekdayOf(day: string): string {
  return new Date(`${day}T12:00:00Z`).toLocaleDateString('fr-FR', { weekday: 'long', timeZone: 'UTC' });
}

/** Évolution d'hier par rapport au même jour de la semaine précédente */
export function weekComparison(total: number, lastWeek: number, yesterday: string): string | null {
  if (!(lastWeek > 0)) return null;
  const pct = Math.round(((total - lastWeek) / lastWeek) * 100);
  const day = weekdayOf(yesterday);
  if (pct === 0) return `Comme ${day} dernier`;
  return `${pct > 0 ? '+' : ''}${pct} % par rapport à ${day} dernier`;
}

/**
 * [withFigures] : le compte a le droit de voir les ventes (view_analytics).
 * null : rien à dire à ce compte.
 */
export function morningSummaryText(s: MorningSummary, withFigures: boolean): MorningSummaryText | null {
  const q = encodeURIComponent(s.business_id);
  const name = s.business_name?.trim() || 'votre boutique';
  const sold = withFigures && s.sales_count > 0;

  const title = sold
    ? `☀️ Hier : ${formatAmount(s.sales_total, s.currency)} · ${plural(s.sales_count, 'vente', 'ventes')}`
    : `☀️ Bonjour, ${name}`;

  const todo = [
    s.orders_todo > 0 ? plural(s.orders_todo, 'commande à traiter', 'commandes à traiter') : null,
    s.appointments_todo > 0 ? plural(s.appointments_todo, 'rendez-vous à confirmer', 'rendez-vous à confirmer') : null,
    s.problems_todo > 0 ? plural(s.problems_todo, 'problème client à régler', 'problèmes clients à régler') : null,
    s.reviews_todo > 0 ? plural(s.reviews_todo, 'avis sans réponse', 'avis sans réponse') : null,
  ].filter((p): p is string => !!p);

  const lines: string[] = [];
  const comparison = sold ? weekComparison(s.sales_total, s.last_week_total, s.yesterday) : null;
  const first = [comparison, ...todo].filter(Boolean).join(' · ');
  if (first) lines.push(`${first}.`);

  const tip = s.tip ? tipText(s.tip, s.pick, q) : null;
  if (tip) {
    lines.push(tip.text);
    // Ce qui attend la boutique passe avant le conseil
    const appPath = s.orders_todo > 0 || s.problems_todo > 0
      ? `/partenaire/commandes?business=${q}`
      : s.appointments_todo > 0 ? `/partenaire/rendez-vous?business=${q}` : tip.appPath;
    return { title, body: lines.join(' '), appPath };
  }
  if (s.pick) {
    lines.push(withFigures && s.sales_count === 0
      ? `Pas de vente hier : partagez « ${s.pick.name} » en statut WhatsApp aujourd’hui.`
      : `À la une aujourd’hui : « ${s.pick.name} », à partager en statut WhatsApp.`);
  }
  if (!lines.length && !sold) return null;

  const appPath = s.pick
    ? pickLink(s.pick, q)
    : s.orders_todo > 0 || s.problems_todo > 0
      ? `/partenaire/commandes?business=${q}`
      : s.appointments_todo > 0
        ? `/partenaire/rendez-vous?business=${q}`
        : openShopLink(q);

  return { title, body: lines.join(' ') || 'Bonne journée !', appPath };
}

/** Écran de l'espace partenaire, par un lien que 1.3.0 ouvre sans effet de bord (voir en-tête) */
export function openShopLink(q: string, screen?: 'catalogue' | 'ma-boutique' | 'inviter'): string {
  return `/partenaire/livraisons?business=${q}${screen ? `&ecran=${screen}` : ''}`;
}

/** « À la une » : lien direct de l'élément, marqué pour les nouvelles versions */
export function pickLink(pick: NonNullable<MorningSummary['pick']>, q: string): string {
  const id = encodeURIComponent(pick.id);
  return pick.kind === 'service'
    ? `/services/${q}?prestation=${id}&a_la_une=1`
    : `/boutique/${q}?produit=${id}&a_la_une=1`;
}

/** Coup de pouce d'une boutique sans vente : une phrase (qui dit où agir), un écran */
export function tipText(
  tip: MorningTip,
  pick: MorningSummary['pick'],
  q: string,
): { text: string; appPath: string } | null {
  switch (tip) {
    case 'first_offer':
      return {
        text: 'Votre boutique est encore vide : ajoutez un premier produit ou une prestation, avec une photo et un prix, pour que les clients d’ELM puissent commander.',
        appPath: openShopLink(q, 'catalogue'),
      };
    case 'add_phone':
      return {
        text: 'Ajoutez votre numéro dans « Ma boutique » : les clients pourront vous appeler ou vous écrire sur WhatsApp.',
        appPath: openShopLink(q, 'ma-boutique'),
      };
    case 'add_photo':
      return {
        text: 'Vos produits n’ont pas encore de photo. Touchez un produit pour en ajouter une : un produit avec photo se vend bien mieux.',
        appPath: openShopLink(q, 'catalogue'),
      };
    case 'invite_clients':
      return {
        text: 'Invitez vos contacts (menu ☰ › « Inviter mes clients ») : ils retrouveront votre boutique dans l’appli et commanderont en quelques touches.',
        appPath: openShopLink(q, 'inviter'),
      };
    case 'share_pick':
      return pick
        ? {
            text: `Faites-vous connaître : partagez « ${pick.name} » en statut WhatsApp aujourd’hui, avec le lien pour commander.`,
            appPath: pickLink(pick, q),
          }
        : tipText('share_shop', null, q);
    case 'share_shop':
      return {
        text: 'Faites-vous connaître : dans « Ma boutique », touchez « Partager sur WhatsApp » et publiez le lien de votre boutique en statut.',
        appPath: openShopLink(q, 'ma-boutique'),
      };
    default:
      return null;
  }
}
