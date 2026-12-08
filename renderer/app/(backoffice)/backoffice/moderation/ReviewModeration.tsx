'use client';

import { useCallback, useEffect, useState } from 'react';
import { CheckCircle2, EyeOff, Flag, Hourglass, RotateCcw, Send, Star, Store } from 'lucide-react';
import { cn } from '@/lib/utils';
import { useNotificationStore } from '@/store/notifications';
import { Modal } from '@/components/ui/Modal';
import { Button, Tabs, Textarea } from '@/components/ui';
import { useUrlTab } from '@/hooks/useUrlTab';
import { refreshBackofficeCounts } from '@/lib/backoffice-counts';
import {
  countReviewsToModerate, getModerationReviews, moderateReview, REVIEW_HOLD_LABEL, REVIEW_REPORT_LABEL,
  type ModeratedReview, type ReviewQueue,
} from '@services/supabase/reviews';

const QUEUES: { id: ReviewQueue; label: string }[] = [
  { id: 'reported', label: 'Signalés' },
  { id: 'held',     label: 'À vérifier' },
  { id: 'hidden',   label: 'Masqués' },
  { id: 'recent',   label: 'Derniers avis' },
];
const QUEUE_IDS = QUEUES.map((q) => q.id);

// Motifs proposés au masquage (repris dans hidden_reason, visible de l'établissement)
const HIDE_PRESETS = [
  'Propos injurieux ou haineux',
  'Données personnelles',
  'Faux avis',
  'Hors sujet / publicité',
];

function Stars({ value }: { value: number }) {
  return (
    <span className="inline-flex gap-0.5" aria-label={`${value} sur 5`}>
      {[1, 2, 3, 4, 5].map((s) => (
        <Star key={s} className={cn('w-4 h-4', s <= value ? 'text-status-warning fill-status-warning' : 'text-content-muted')} />
      ))}
    </span>
  );
}

const fmt = (iso: string) => new Date(iso).toLocaleString('fr-FR', { dateStyle: 'short', timeStyle: 'short' });

/**
 * Onglet « Avis » de /backoffice/moderation (migrations 194-195) : avis signalés par les
 * établissements, avis retenus avant publication (signal d'auto-évaluation), avis
 * masqués, et derniers avis (pour repérer un abus non signalé).
 * Masquer retire l'avis de l'app et de la moyenne ; rétablir le remet ; classer
 * maintient l'avis et clôt le signalement (plus re-signalable) ; publier libère un
 * avis retenu.
 */
export function ReviewModeration({ onCountChange }: { onCountChange?: (reported: number) => void }) {
  const { success, error: notifError } = useNotificationStore();
  // File dans l'URL (?tab=reviews&queue=held) : lien direct vers « À vérifier »
  const [queue, setQueue] = useUrlTab<ReviewQueue>('reported', QUEUE_IDS, 'queue');
  const [reviews, setReviews] = useState<ModeratedReview[]>([]);
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [hiding, setHiding] = useState<ModeratedReview | null>(null);
  const [hideReason, setHideReason] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const list = await getModerationReviews(queue);
      setReviews(list);
      if (onCountChange) countReviewsToModerate().then(onCountChange).catch(() => {});
    } catch {
      notifError('Impossible de charger les avis. La migration 194 est-elle appliquée ?');
    } finally {
      setLoading(false);
    }
  }, [queue, notifError, onCountChange]);

  useEffect(() => { load(); }, [load]);

  async function act(review: ModeratedReview, action: 'hide' | 'restore' | 'dismiss' | 'approve', reason?: string) {
    setBusyId(review.id);
    try {
      await moderateReview(review.id, action, reason);
      success(
        action === 'hide' ? 'Avis masqué.'
        : action === 'restore' ? 'Avis de nouveau visible.'
        : action === 'approve' ? 'Avis publié.'
        : 'Signalement classé, avis maintenu.',
      );
      setHiding(null);
      await load();
      refreshBackofficeCounts();
    } catch {
      notifError('L’action a échoué. Réessayez.');
    } finally {
      setBusyId(null);
    }
  }

  function openHide(review: ModeratedReview) {
    setHiding(review);
    const preset = review.report_reason && review.report_reason !== 'other'
      ? HIDE_PRESETS[['insult', 'personal_data', 'fake', 'off_topic'].indexOf(review.report_reason)]
      : '';
    setHideReason(preset ?? '');
  }

  return (
    <div className="space-y-4">
      <Tabs tabs={QUEUES} value={queue} onChange={setQueue} />

      {loading ? (
        <div className="space-y-3">
          {[0, 1, 2].map((i) => <div key={i} className="card h-28 animate-pulse" />)}
        </div>
      ) : reviews.length === 0 ? (
        <div className="card p-16 text-center space-y-3 border-dashed">
          <Star className="mx-auto text-content-muted" size={40} />
          <p className="text-content-muted font-medium">
            {queue === 'reported'
              ? 'Aucun avis signalé. Les établissements peuvent signaler un avis depuis leur espace (Avis clients).'
              : queue === 'held'
                ? 'Aucun avis en attente. Un avis est retenu quand il ressemble à une auto-évaluation de la boutique.'
              : queue === 'hidden'
                ? 'Aucun avis masqué.'
                : 'Aucun avis pour le moment.'}
          </p>
        </div>
      ) : (
        <div className="space-y-3">
          {reviews.map((r) => {
            const busy = busyId === r.id;
            const pending = !!r.reported_at && !r.report_resolved_at;
            return (
              <div key={r.id} className="card p-5 space-y-3">
                <div className="flex items-center gap-3 min-w-0">
                  <div className="w-10 h-10 rounded-lg bg-surface-input border border-surface-border overflow-hidden flex items-center justify-center shrink-0">
                    {r.business?.logo_url
                      ? <img src={r.business.logo_url} alt="" className="w-full h-full object-contain" />
                      : <Store className="w-4 h-4 text-content-muted" />}
                  </div>
                  <div className="min-w-0 flex-1">
                    <p className="font-bold text-content-primary truncate">{r.business?.name ?? 'Établissement supprimé'}</p>
                    <div className="flex flex-wrap items-center gap-2 text-xs text-content-muted">
                      <Stars value={r.rating} />
                      <span>{r.author_name ?? 'Client vérifié'} · {fmt(r.created_at)} · {r.source === 'service_order' ? 'prestation' : 'commande'}</span>
                    </div>
                  </div>
                </div>

                {r.comment
                  ? <p className="text-sm text-content-primary whitespace-pre-wrap">{r.comment}</p>
                  : <p className="text-sm text-content-muted italic">Note sans commentaire</p>}

                {r.reply && (
                  <div className="rounded-lg border-l-4 border-brand-600 bg-surface-input px-3 py-2 text-sm">
                    <p className="text-xs font-semibold text-content-brand">Réponse de l’établissement</p>
                    <p className="text-content-primary whitespace-pre-wrap">{r.reply}</p>
                  </div>
                )}

                {r.reported_at && (
                  <div className="rounded-lg bg-badge-warning px-3 py-2 text-sm space-y-0.5">
                    <p className="flex items-center gap-1.5 font-semibold text-status-warning">
                      <Flag size={14} />
                      Signalé par l’établissement le {fmt(r.reported_at)}
                      {r.report_reason && ` · ${REVIEW_REPORT_LABEL[r.report_reason]}`}
                      {r.report_resolved_at && ' · tranché'}
                    </p>
                    {r.report_details && <p className="text-content-primary whitespace-pre-wrap">{r.report_details}</p>}
                  </div>
                )}

                {r.held_at && !r.hidden_at && (
                  <div className="rounded-lg bg-badge-info px-3 py-2 text-sm space-y-0.5">
                    <p className="flex items-center gap-1.5 font-semibold text-status-info">
                      <Hourglass size={14} />
                      Retenu avant publication le {fmt(r.held_at)}
                    </p>
                    {(r.held_reasons ?? []).map((reason) => (
                      <p key={reason} className="text-content-primary">· {REVIEW_HOLD_LABEL[reason] ?? reason}</p>
                    ))}
                  </div>
                )}

                {r.hidden_at && (
                  <p className="text-sm text-status-error font-semibold">
                    Masqué le {fmt(r.hidden_at)}{r.hidden_reason ? ` · ${r.hidden_reason}` : ''}
                  </p>
                )}

                <div className="flex flex-wrap gap-2">
                  {r.hidden_at ? (
                    <Button variant="secondary" size="lg" loading={busy} icon={<RotateCcw size={16} />} onClick={() => act(r, 'restore')}>
                      Rétablir l’avis
                    </Button>
                  ) : (
                    <Button variant="danger" size="lg" disabled={busy} icon={<EyeOff size={16} />} onClick={() => openHide(r)}>
                      Masquer l’avis
                    </Button>
                  )}
                  {r.held_at && !r.hidden_at && (
                    <Button variant="secondary" size="lg" loading={busy} icon={<Send size={16} />} onClick={() => act(r, 'approve')}>
                      Publier l’avis
                    </Button>
                  )}
                  {pending && !r.hidden_at && (
                    <Button variant="secondary" size="lg" loading={busy} icon={<CheckCircle2 size={16} />} onClick={() => act(r, 'dismiss')}>
                      Maintenir l’avis
                    </Button>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      )}

      {hiding && (
        <Modal onClose={() => setHiding(null)} title="Masquer cet avis ?">
          <div className="space-y-4">
            <p className="text-sm text-content-secondary">
              L’avis disparaît de l’app ELM Boutique et ne compte plus dans la moyenne. L’établissement voit
              « Masqué par ELM » et le motif. Vous pourrez le rétablir depuis « Masqués ».
            </p>
            <div className="flex flex-wrap gap-2">
              {HIDE_PRESETS.map((preset) => (
                <button
                  key={preset}
                  type="button"
                  onClick={() => setHideReason(preset)}
                  className={cn(
                    'px-3 py-1.5 rounded-full text-xs font-medium border',
                    hideReason === preset ? 'bg-brand-600 text-white border-brand-600' : 'border-surface-border text-content-secondary',
                  )}
                >
                  {preset}
                </button>
              ))}
            </div>
            <Textarea label="Motif" value={hideReason} onChange={(e) => setHideReason(e.target.value)} maxLength={500} rows={2} />
            <div className="flex justify-end gap-2">
              <Button variant="secondary" size="lg" onClick={() => setHiding(null)}>Annuler</Button>
              <Button
                variant="danger"
                size="lg"
                disabled={!hideReason.trim()}
                loading={busyId === hiding.id}
                onClick={() => act(hiding, 'hide', hideReason)}
              >
                Masquer
              </Button>
            </div>
          </div>
        </Modal>
      )}
    </div>
  );
}
