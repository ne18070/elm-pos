'use client';

import { useCallback, useEffect, useState } from 'react';
import { Flag, MessageSquareReply, Star, Store } from 'lucide-react';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { Badge, Button, EmptyState, Select, SkeletonCard, Tabs, Textarea } from '@/components/ui';
import { useUrlTab } from '@/hooks/useUrlTab';
import { cn } from '@/lib/utils';
import {
  getReviewSummary, listReviews, replyToReview, reportReview, REVIEWS_PAGE_SIZE,
  REVIEW_REPORT_REASONS, REVIEW_REPORT_LABEL,
  type BusinessReview, type ReviewReportReason, type ReviewSummary,
} from '@services/supabase/reviews';

function Stars({ value, size = 'w-4 h-4' }: { value: number; size?: string }) {
  return (
    <span className="inline-flex gap-0.5" aria-label={`${value} sur 5`}>
      {[1, 2, 3, 4, 5].map((s) => (
        <Star
          key={s}
          className={cn(size, s <= Math.round(value) ? 'text-status-warning fill-status-warning' : 'text-content-muted')}
        />
      ))}
    </span>
  );
}

type ReviewFilter = 'all' | 'unanswered';
const REVIEW_FILTERS: { id: ReviewFilter; label: string }[] = [
  { id: 'all',        label: 'Tous' },
  { id: 'unanswered', label: 'Sans réponse' },
];
const REVIEW_FILTER_IDS = REVIEW_FILTERS.map((f) => f.id);

const fmtDate = (iso: string) => new Date(iso).toLocaleDateString('fr-FR');
const fmtRating = (v: number) => v.toFixed(1).replace('.', ',');

/**
 * Paramètres › Avis clients : avis vérifiés (migration 192) et réponse publique de
 * l'établissement (migration 193). Réservé au propriétaire / admin / manager : la
 * base ne montre les avis qu'à eux (migration 196) et refuse la réponse aux autres.
 */
export function ReviewsSection() {
  const { business } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();

  const [summary, setSummary] = useState<ReviewSummary | null>(null);
  const [reviews, setReviews] = useState<BusinessReview[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [hasMore, setHasMore] = useState(false);
  // Filtre dans l'URL (/settings?section=reviews&reviews=unanswered)
  const [filter, setFilter] = useUrlTab<ReviewFilter>('all', REVIEW_FILTER_IDS, 'reviews');
  const unansweredOnly = filter === 'unanswered';
  const [loadError, setLoadError] = useState<string | null>(null);

  // Réponse en cours de saisie (un avis à la fois)
  const [editingId, setEditingId] = useState<string | null>(null);
  const [draft, setDraft] = useState('');
  const [saving, setSaving] = useState(false);

  // Signalement à ELM en cours de saisie (migration 194)
  const [reportingId, setReportingId] = useState<string | null>(null);
  const [reportReason, setReportReason] = useState<ReviewReportReason | ''>('');
  const [reportDetails, setReportDetails] = useState('');

  const load = useCallback(async () => {
    if (!business?.id) return;
    setLoading(true);
    setLoadError(null);
    try {
      const [s, page] = await Promise.all([
        getReviewSummary(business.id),
        listReviews(business.id, { unansweredOnly }),
      ]);
      setSummary(s);
      setReviews(page);
      setHasMore(page.length === REVIEWS_PAGE_SIZE);
    } catch (e) {
      setLoadError(e instanceof Error ? e.message : 'Chargement impossible');
    } finally {
      setLoading(false);
    }
  }, [business?.id, unansweredOnly]);

  useEffect(() => { load(); }, [load]);

  async function loadMore() {
    if (!business?.id) return;
    setLoadingMore(true);
    try {
      const page = await listReviews(business.id, { offset: reviews.length, unansweredOnly });
      setReviews((prev) => [...prev, ...page]);
      setHasMore(page.length === REVIEWS_PAGE_SIZE);
    } catch (e) {
      notifError(e instanceof Error ? e.message : 'Chargement impossible');
    } finally {
      setLoadingMore(false);
    }
  }

  function startReply(review: BusinessReview) {
    setEditingId(review.id);
    setDraft(review.reply ?? '');
  }

  async function save(review: BusinessReview, text: string) {
    setSaving(true);
    try {
      await replyToReview(review.id, text);
      const reply = text.trim() || null;
      setReviews((prev) => {
        const next = prev.map((r) => r.id === review.id
          ? { ...r, reply, replied_at: reply ? new Date().toISOString() : null }
          : r);
        // Filtre « Sans réponse » : l'avis traité quitte la liste
        return unansweredOnly && reply ? next.filter((r) => r.id !== review.id) : next;
      });
      setEditingId(null);
      success(reply ? 'Réponse publiée' : 'Réponse retirée');
    } catch (e) {
      notifError(e instanceof Error ? e.message : 'Réponse non enregistrée');
    } finally {
      setSaving(false);
    }
  }

  function startReport(review: BusinessReview) {
    setEditingId(null);
    setReportingId(review.id);
    setReportReason('');
    setReportDetails('');
  }

  async function sendReport(review: BusinessReview) {
    if (!reportReason) return;
    setSaving(true);
    try {
      await reportReview(review.id, reportReason, reportDetails);
      const now = new Date().toISOString();
      setReviews((prev) => prev.map((r) => r.id === review.id
        ? { ...r, reported_at: r.reported_at ?? now, report_reason: reportReason, report_details: reportDetails.trim() || null }
        : r));
      setReportingId(null);
      success('Avis signalé à ELM. Nous l’examinons sous 24 h.');
    } catch (e) {
      notifError(e instanceof Error ? e.message : 'Signalement non envoyé');
    } finally {
      setSaving(false);
    }
  }

  if (!business) return null;

  return (
    <div className="space-y-4">
      <p className="text-sm text-content-secondary">
        Seuls les clients qui ont reçu leur commande ou leur prestation peuvent noter, une fois par achat.
        Votre réponse est <strong className="text-content-primary">publique</strong> : elle s&apos;affiche sous
        l&apos;avis dans l&apos;app ELM Boutique. Remerciez, expliquez, proposez une solution.
      </p>

      {summary && summary.count > 0 && summary.average != null && (
        <div className="flex items-center gap-4 rounded-xl border border-surface-border bg-surface-input p-4">
          <span className="text-3xl font-black text-content-primary">{fmtRating(summary.average)}</span>
          <div>
            <Stars value={summary.average} />
            <p className="text-xs text-content-secondary mt-0.5">{summary.count} avis vérifiés</p>
          </div>
        </div>
      )}

      <Tabs tabs={REVIEW_FILTERS} value={filter} onChange={setFilter} />

      {loading ? (
        <div className="space-y-3">{[0, 1, 2].map((i) => <SkeletonCard key={i} />)}</div>
      ) : loadError ? (
        <EmptyState
          compact
          icon={Star}
          title="Avis indisponibles"
          description={`${loadError}. Si la migration 192 n'est pas encore appliquée, les avis apparaîtront ensuite.`}
          action={<Button variant="secondary" onClick={load}>Réessayer</Button>}
        />
      ) : reviews.length === 0 ? (
        <EmptyState
          compact
          icon={Star}
          title={unansweredOnly ? 'Tout est répondu' : 'Pas encore d’avis'}
          description={unansweredOnly
            ? 'Vous avez répondu à tous les avis visibles.'
            : 'Vos clients peuvent noter dans l’app après avoir reçu leur commande, ou depuis le suivi d’une prestation terminée.'}
        />
      ) : (
        <ul className="divide-y divide-surface-border">
          {reviews.map((review) => (
            <li key={review.id} className="py-4 space-y-2">
              <div className="flex items-center gap-2 flex-wrap">
                <Stars value={review.rating} />
                <span className="text-xs text-content-secondary">
                  {review.author_name ?? 'Client vérifié'} · {fmtDate(review.created_at)} ·{' '}
                  {review.source === 'service_order' ? 'prestation' : 'commande'}
                </span>
                {review.hidden_at && <Badge tone="neutral">Masqué par ELM</Badge>}
                {/* Retenu (migration 195) : pas encore public, ni dans la moyenne */}
                {review.held_at && !review.hidden_at && <Badge tone="info">En vérification par ELM · pas encore public</Badge>}
                {review.reported_at && !review.report_resolved_at && !review.hidden_at && (
                  <Badge tone="info">
                    Signalé{review.report_reason ? ` (${REVIEW_REPORT_LABEL[review.report_reason]})` : ''} · en cours d&apos;examen
                  </Badge>
                )}
                {review.report_resolved_at && !review.hidden_at && <Badge tone="neutral">Examiné · maintenu par ELM</Badge>}
                {!review.reply && !review.hidden_at && <Badge tone="warning">Sans réponse</Badge>}
              </div>
              {review.comment && <p className="text-sm text-content-primary whitespace-pre-line">{review.comment}</p>}
              {review.hidden_at && review.hidden_reason && (
                <p className="text-xs text-content-secondary">Motif du masquage : {review.hidden_reason}</p>
              )}

              {reportingId === review.id ? (
                <div className="space-y-2 rounded-xl border border-surface-border p-3">
                  <p className="text-sm text-content-secondary">
                    ELM examine l&apos;avis sous 24 h et le masque s&apos;il enfreint les règles. Un avis
                    simplement négatif reste visible : répondez-y plutôt.
                  </p>
                  <Select
                    label="Motif"
                    value={reportReason}
                    onChange={(e) => setReportReason(e.target.value as ReviewReportReason)}
                  >
                    <option value="" disabled>Choisir…</option>
                    {REVIEW_REPORT_REASONS.map((r) => (
                      <option key={r.value} value={r.value}>{r.label} — {r.hint}</option>
                    ))}
                  </Select>
                  <Textarea
                    label="Détail (facultatif)"
                    value={reportDetails}
                    onChange={(e) => setReportDetails(e.target.value)}
                    maxLength={1000}
                    rows={2}
                    hint={reportReason === 'fake' ? 'Ex. : aucun client à ce nom, commande annulée…' : undefined}
                  />
                  <div className="flex flex-wrap gap-2">
                    <Button variant="danger" onClick={() => sendReport(review)} loading={saving} disabled={!reportReason}>
                      Signaler à ELM
                    </Button>
                    <Button variant="ghost" onClick={() => setReportingId(null)} disabled={saving}>Annuler</Button>
                  </div>
                </div>
              ) : editingId === review.id ? (
                <div className="space-y-2">
                  <Textarea
                    label={`Réponse publique de ${business.name}`}
                    value={draft}
                    onChange={(e) => setDraft(e.target.value)}
                    maxLength={1000}
                    rows={3}
                    autoFocus
                    hint={`${draft.length} / 1000`}
                  />
                  <div className="flex flex-wrap gap-2">
                    <Button onClick={() => save(review, draft)} loading={saving} disabled={!draft.trim()}>
                      Publier la réponse
                    </Button>
                    <Button variant="ghost" onClick={() => setEditingId(null)} disabled={saving}>Annuler</Button>
                    {review.reply && (
                      <Button variant="danger" onClick={() => save(review, '')} disabled={saving}>
                        Retirer la réponse
                      </Button>
                    )}
                  </div>
                </div>
              ) : (
                <>
                  {review.reply && (
                    <div className="rounded-lg border-l-4 border-brand-600 bg-surface-input px-3 py-2">
                      <p className="flex items-center gap-1.5 text-xs font-semibold text-content-brand">
                        <Store className="w-3.5 h-3.5" />
                        Réponse de {business.name}{review.replied_at ? ` · ${fmtDate(review.replied_at)}` : ''}
                      </p>
                      <p className="text-sm text-content-primary mt-1 whitespace-pre-line">{review.reply}</p>
                    </div>
                  )}
                  {!review.hidden_at && (
                    <div className="flex flex-wrap gap-1">
                      <Button
                        variant="ghost"
                        size="sm"
                        icon={<MessageSquareReply className="w-4 h-4" />}
                        onClick={() => startReply(review)}
                      >
                        {review.reply ? 'Modifier la réponse' : 'Répondre'}
                      </Button>
                      {!review.reported_at && !review.report_resolved_at && (
                        <Button variant="ghost" size="sm" icon={<Flag className="w-4 h-4" />} onClick={() => startReport(review)}>
                          Signaler à ELM
                        </Button>
                      )}
                    </div>
                  )}
                </>
              )}
            </li>
          ))}
        </ul>
      )}

      {hasMore && !loading && (
        <Button variant="secondary" onClick={loadMore} loading={loadingMore}>Voir plus d&apos;avis</Button>
      )}
    </div>
  );
}
