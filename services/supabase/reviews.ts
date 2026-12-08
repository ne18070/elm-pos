import { supabase } from './client';

// Avis clients vérifiés (migrations 192-195) : un avis par achat réel, une réponse
// publique de l'établissement par avis. L'avis lui-même n'est jamais modifiable ici.

export interface BusinessReview {
  id:          string;
  rating:      number;
  comment:     string | null;
  author_name: string | null;
  source:      'boutique_order' | 'service_order';
  created_at:  string;
  reply:       string | null;
  replied_at:  string | null;
  /** Masqué par la modération ELM : visible seulement de l'établissement */
  hidden_at:   string | null;
  hidden_reason?:      string | null;
  /** Signalé à ELM par l'établissement (migration 194) */
  reported_at?:        string | null;
  report_reason?:      ReviewReportReason | null;
  report_details?:     string | null;
  /** ELM a tranché (avis masqué, ou maintenu) */
  report_resolved_at?: string | null;
  /** Retenu avant publication : signal d'auto-évaluation, en attente d'ELM (migration 195) */
  held_at?:            string | null;
  held_reasons?:       ReviewHoldReason[] | null;
}

export type ReviewHoldReason = 'shop_phone' | 'fast' | 'repeat_client' | 'burst';

/** Pourquoi un avis est retenu (backoffice seulement — jamais montré à l'établissement) */
export const REVIEW_HOLD_LABEL: Record<ReviewHoldReason, string> = {
  shop_phone:    'Numéro du client = numéro de l’établissement',
  fast:          'Avis moins de 30 min après la commande',
  repeat_client: 'Même numéro déjà auteur d’un avis (30 jours)',
  burst:         '10 avis ou plus en 24 h',
};

export type ReviewReportReason = 'insult' | 'personal_data' | 'fake' | 'off_topic' | 'other';

export const REVIEW_REPORT_REASONS: { value: ReviewReportReason; label: string; hint: string }[] = [
  { value: 'insult',        label: 'Propos injurieux',     hint: 'Insultes, menaces, propos haineux' },
  { value: 'personal_data', label: 'Données personnelles', hint: 'Nom complet, numéro, adresse d’un employé…' },
  { value: 'fake',          label: 'Faux avis',            hint: 'Pas un vrai client, concurrent, erreur de boutique' },
  { value: 'off_topic',     label: 'Hors sujet / publicité', hint: 'Sans rapport avec l’achat' },
  { value: 'other',         label: 'Autre',                hint: 'Précisez dans le détail' },
];

export const REVIEW_REPORT_LABEL: Record<ReviewReportReason, string> =
  Object.fromEntries(REVIEW_REPORT_REASONS.map((r) => [r.value, r.label])) as Record<ReviewReportReason, string>;

export interface ReviewSummary {
  count:        number;
  average:      number | null;
  distribution: Record<'1' | '2' | '3' | '4' | '5', number>;
}

export const REVIEWS_PAGE_SIZE = 20;

export async function getReviewSummary(businessId: string): Promise<ReviewSummary> {
  const { data, error } = await supabase.rpc('business_review_summary', { p_business_id: businessId });
  if (error) throw new Error(error.message);
  const raw = (data ?? {}) as unknown as Partial<ReviewSummary>;
  return {
    count:        Number(raw.count ?? 0),
    average:      raw.average == null ? null : Number(raw.average),
    distribution: { '1': 0, '2': 0, '3': 0, '4': 0, '5': 0, ...(raw.distribution ?? {}) },
  };
}

/** Avis de l'établissement (lecture des membres, RLS), masqués compris */
export async function listReviews(
  businessId: string,
  { offset = 0, unansweredOnly = false }: { offset?: number; unansweredOnly?: boolean } = {},
): Promise<BusinessReview[]> {
  let query = supabase
    .from('business_reviews')
    .select('id, rating, comment, author_name, source, created_at, reply, replied_at, hidden_at, hidden_reason, reported_at, report_reason, report_details, report_resolved_at, held_at')
    .eq('business_id', businessId);
  if (unansweredOnly) query = query.is('reply', null).is('hidden_at', null);
  const { data, error } = await query
    .order('created_at', { ascending: false })
    .range(offset, offset + REVIEWS_PAGE_SIZE - 1);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as BusinessReview[];
}

/** Réponse publique ; texte vide = réponse retirée. Propriétaire / admin / manager. */
export async function replyToReview(reviewId: string, reply: string): Promise<void> {
  const { error } = await supabase.rpc('reply_business_review', { p_review_id: reviewId, p_reply: reply.trim() });
  if (error) throw new Error(error.message.replace(/^ACCES_REFUSE:\s*/, ''));
}

/** Signale l'avis à ELM (propriétaire / admin / manager). Une fois tranché, plus re-signalable. */
export async function reportReview(reviewId: string, reason: ReviewReportReason, details?: string): Promise<void> {
  const { error } = await supabase.rpc('report_business_review', {
    p_review_id: reviewId,
    p_reason:    reason,
    p_details:   details?.trim() || undefined,
  });
  if (error) throw new Error(error.message.replace(/^ACCES_REFUSE:\s*/, ''));
}

// ── Backoffice (superadmin, migration 194) ────────────────────────────────────

export interface ModeratedReview extends BusinessReview {
  business_id: string;
  business?:   { name: string; logo_url: string | null } | null;
}

export type ReviewQueue = 'reported' | 'held' | 'hidden' | 'recent';

const MODERATION_COLUMNS =
  'id, business_id, rating, comment, author_name, source, created_at, reply, replied_at, hidden_at, hidden_reason, '
  + 'reported_at, report_reason, report_details, report_resolved_at, held_at, held_reasons, '
  + 'business:businesses(name, logo_url)';

/**
 * reported = signalés non tranchés, held = retenus avant publication (plus anciens d'abord) ;
 * hidden = masqués ; recent = derniers avis
 */
export async function getModerationReviews(queue: ReviewQueue): Promise<ModeratedReview[]> {
  let query = supabase.from('business_reviews').select(MODERATION_COLUMNS);
  if (queue === 'reported') {
    query = query.not('reported_at', 'is', null).is('report_resolved_at', null).order('reported_at', { ascending: true });
  } else if (queue === 'held') {
    query = query.not('held_at', 'is', null).is('hidden_at', null).order('held_at', { ascending: true });
  } else if (queue === 'hidden') {
    query = query.not('hidden_at', 'is', null).order('hidden_at', { ascending: false });
  } else {
    query = query.order('created_at', { ascending: false });
  }
  const { data, error } = await query.limit(200);
  if (error) throw new Error(error.message);
  return (data ?? []) as unknown as ModeratedReview[];
}

/** Avis qui attendent ELM : signalés non tranchés + retenus avant publication */
export async function countReviewsToModerate(): Promise<number> {
  const { count, error } = await supabase
    .from('business_reviews')
    .select('id', { count: 'exact', head: true })
    .or('and(reported_at.not.is.null,report_resolved_at.is.null),and(held_at.not.is.null,hidden_at.is.null)');
  if (error) throw new Error(error.message);
  return count ?? 0;
}

export async function moderateReview(
  reviewId: string,
  action: 'hide' | 'restore' | 'dismiss' | 'approve',
  reason?: string,
): Promise<void> {
  const { error } = await supabase.rpc('moderate_business_review', {
    p_review_id: reviewId,
    p_action:    action,
    p_reason:    reason?.trim() || undefined,
  });
  if (error) throw new Error(error.message);
}
