'use client';
import { toUserError } from '@/lib/user-error';
import { displayCurrency, formatCurrency } from '@/lib/utils';

import { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import {
  CheckCircle, Clock, Loader2, RefreshCw, Send, Calendar,
  AlertTriangle, ChevronDown, Package, RotateCcw, FileText, Download, Receipt,
} from 'lucide-react';
import { format, differenceInDays } from 'date-fns';
import { fr } from 'date-fns/locale';
import { useSubscriptionStore } from '@/store/subscription';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import {
  getPlans, getSubscription, getMySubscriptionRequests, getMySubscriptionInvoices,
  getPaymentSettings, submitSubscriptionRequest, getEffectiveStatus, getMobilePayment,
  type Plan, type SubscriptionRequest, type SubscriptionInvoice,
} from '@services/supabase/subscriptions';
import { getDefaultRoute } from '@/lib/getDefaultRoute';
import { annualSavingsPercent, annualSavingsLabel, formatSavings } from '@/lib/plan-pricing';
import { downloadSubscriptionInvoice } from '@/lib/subscription-invoice-pdf';
import { MobileMoneyPayment } from './MobileMoneyPayment';
import { ENABLED_LOOV_OPERATORS } from '@/lib/loov-operators';
import { LoadingSkeleton } from '@/components/ui';
import { isPermissionFeatureEnabled } from '@/lib/permissions';

// -- Status badge config -------------------------------------------------------

const REQ_STATUS: Record<string, { label: string; bg: string; text: string; border: string }> = {
  pending:  { label: 'En attente',  bg: 'bg-badge-warning', text: 'text-status-warning',  border: 'border-status-warning/50'  },
  approved: { label: 'Approuvée',   bg: 'bg-badge-success', text: 'text-status-success',  border: 'border-status-success/50'  },
  rejected: { label: 'Rejetée',     bg: 'bg-badge-error',   text: 'text-status-error',    border: 'border-status-error/50'    },
};

// -- Page ----------------------------------------------------------------------

export default function BillingPage() {
  const { effectiveStatus, trialDaysRemaining, subscription, setSubscription, paymentSettings } = useSubscriptionStore();
  const { business, user } = useAuthStore();
  const { error: notifError, success: notifSuccess } = useNotificationStore();
  const router = useRouter();

  const [loading, setLoading]           = useState(true);
  const [checking, setChecking]         = useState(false);
  const [allPlans, setAllPlans]         = useState<Plan[]>([]);
  const [period, setPeriod]             = useState<'monthly' | 'annual'>('monthly');
  const [selectedPlan, setSelectedPlan] = useState<Plan | null>(null);
  const [step, setStep]                 = useState<'form' | 'sent'>('form');
  const [submitting, setSubmitting]     = useState(false);
  const [submitError, setSubmitError]   = useState('');
  const [myRequests, setMyRequests]     = useState<SubscriptionRequest[]>([]);
  const [showRenew, setShowRenew]       = useState(false);
  // null = échec du chargement (distinct de « aucune facture »)
  const [invoices, setInvoices]         = useState<SubscriptionInvoice[] | null>([]);
  const [downloading, setDownloading]   = useState<string | null>(null);

  async function handleDownload(invoice: SubscriptionInvoice) {
    setDownloading(invoice.id);
    try {
      // Mentions vendeur à jour (le store peut dater du chargement de l'app)
      const seller = await getPaymentSettings().catch(() => paymentSettings);
      downloadSubscriptionInvoice(invoice, seller ?? paymentSettings);
    } catch (e) {
      notifError(toUserError(e));
    } finally {
      setDownloading(null);
    }
  }

  const status     = effectiveStatus();
  const days       = trialDaysRemaining();
  const activePlan = allPlans.find((p) => p.id === subscription?.plan_id) ?? null;

  const expiresAt    = subscription?.expires_at ? new Date(subscription.expires_at) : null;
  const daysLeft     = expiresAt ? differenceInDays(expiresAt, new Date()) : null;
  const expiringSoon = daysLeft !== null && daysLeft < 30 && status === 'active';

  async function handleCheck() {
    if (!user) return;
    setChecking(true);
    try {
      const sub = await getSubscription(user.id, business?.id);
      setSubscription(sub);
      if (getEffectiveStatus(sub) === 'active') {
        router.replace(getDefaultRoute(user?.role, business as any));
      }
    } catch (e) {
      notifError(toUserError(e));
    } finally {
      setChecking(false);
    }
  }

  /** Paiement mobile money confirmé : statut et factures à jour, sans quitter la page. */
  async function handlePaid() {
    if (!user) return;
    const [sub, inv] = await Promise.all([
      getSubscription(user.id, business?.id).catch(() => null),
      getMySubscriptionInvoices().catch(() => null),
    ]);
    if (sub) setSubscription(sub);
    if (inv) setInvoices(inv);
    notifSuccess('Paiement reçu — votre abonnement est actif.');
    setShowRenew(false);
  }

  // Retour de l'app Wave (return_url = /billing?payment=<id>) : la page a été rechargée,
  // on reprend le suivi de la tentative jusqu'à l'activation.
  const [returningPayment, setReturningPayment] = useState<string | null>(null);
  useEffect(() => {
    if (!user) return;
    const id = new URLSearchParams(window.location.search).get('payment');
    if (!id || !/^[0-9a-f-]{36}$/i.test(id)) return;
    setReturningPayment(id);
    let cancelled = false;
    (async () => {
      const deadline = Date.now() + 2 * 60_000;
      while (!cancelled && Date.now() < deadline) {
        try {
          const p = await getMobilePayment(id);
          if (p.status === 'succeeded' && p.activated) { await handlePaid(); break; }
          if (p.status === 'failed' || p.status === 'expired') {
            notifError(p.status === 'expired'
              ? "Le paiement n'a pas été validé à temps. Aucun montant n'a été débité."
              : 'Le paiement a été refusé. Aucun montant n\'a été débité.');
            break;
          }
        } catch { /* réseau instable : on réessaie */ }
        await new Promise((r) => setTimeout(r, 3_000));
      }
      if (!cancelled) {
        setReturningPayment(null);
        router.replace('/billing');
      }
    })();
    return () => { cancelled = true; };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user?.id]);

  async function handleSubmit() {
    if (!business || !selectedPlan) return;
    setSubmitting(true);
    setSubmitError('');
    try {
      await submitSubscriptionRequest(business.id, selectedPlan.id, '');
      setStep('sent');
      const reqs = await getMySubscriptionRequests(business.id);
      setMyRequests(reqs);
    } catch (e) {
      setSubmitError(toUserError(e));
    } finally {
      setSubmitting(false);
    }
  }

  useEffect(() => {
    // `business` peut être temporairement null pendant le chargement initial du store
    // auth (ex: juste après l'onboarding) — ne pas rester bloqué sur le spinner tant
    // qu'il ne se résout pas : cet effet se relance dès que business?.id devient dispo.
    if (!business) { setLoading(false); return; }
    setLoading(true);
    Promise.all([
      getPlans(),
      getMySubscriptionRequests(business.id),
      getMySubscriptionInvoices().catch(() => null),
    ])
      .then(([p, reqs, inv]) => {
        setAllPlans(p);
        const firstPaid = p.find((pl) => pl.price > 0 && pl.duration_days < 300);
        if (firstPaid) setSelectedPlan(firstPaid);
        setMyRequests(reqs);
        setInvoices(inv);
        if (reqs.some((r) => r.status === 'pending')) setStep('sent');
      })
      .finally(() => setLoading(false));
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [business?.id]);

  if (loading) {
    return (
      <LoadingSkeleton variant="page" />
    );
  }

  const paidMonthly    = allPlans.filter((p) => p.price > 0 && p.duration_days < 300);
  const paidAnnual     = allPlans.filter((p) => p.price > 0 && p.duration_days >= 300);
  const hasAnnual      = paidAnnual.length > 0;
  const hasMonthly     = paidMonthly.length > 0;
  const shownPlans     = period === 'annual' && hasAnnual ? paidAnnual : paidMonthly;
  const showPlanSelect = step === 'form' && (status !== 'active' || showRenew);

  return (
    <div className="h-full overflow-y-auto p-6">
      <div className="max-w-3xl mx-auto space-y-6">

        {/* -- En-tête -- */}
        <div>
          <h1 className="text-xl font-bold text-content-primary">Abonnement & Facturation</h1>
          <p className="text-sm text-content-secondary mt-0.5">
            Gérez votre plan, retrouvez vos paiements et téléchargez vos factures.
          </p>
        </div>

        {returningPayment && (
          <div className="flex items-center gap-3 rounded-xl border border-brand-600/40 bg-badge-brand px-4 py-3 text-sm text-content-primary" aria-live="polite">
            <Loader2 className="w-4 h-4 animate-spin text-content-brand shrink-0" />
            Vérification de votre paiement… votre abonnement s&apos;active dès sa confirmation.
          </div>
        )}

        {/* -- Statut actuel -- */}
        <div className={`rounded-2xl border p-5 space-y-3
          ${status === 'active' ? 'border-status-success/50 bg-badge-success'
          : status === 'trial'  ? 'border-status-warning/50 bg-badge-warning'
                                : 'border-status-error/50 bg-badge-error'}`}
        >
          <div className="flex items-start justify-between gap-4">
            <div className="flex items-start gap-3">
              {status === 'active'
                ? <CheckCircle className="w-5 h-5 text-status-success shrink-0 mt-0.5" />
                : <Clock className={`w-5 h-5 shrink-0 mt-0.5 ${status === 'trial' ? 'text-status-warning' : 'text-status-error'}`} />
              }
              <div>
                <p className="font-semibold text-content-primary">
                  {status === 'active' ? 'Abonnement actif'
                    : status === 'trial' ? "Période d'essai"
                    : 'Accès expiré'}
                </p>
                <p className="text-sm text-content-secondary mt-0.5">
                  {status === 'active' && expiresAt &&
                    `Valide jusqu'au ${format(expiresAt, 'dd MMMM yyyy', { locale: fr })}`}
                  {status === 'trial' &&
                    (days === 0 ? "Expire aujourd'hui"
                      : `${days} jour${days > 1 ? 's' : ''} restant${days > 1 ? 's' : ''}`)}
                  {(status === 'expired' || status === 'none') &&
                    'Souscrivez un abonnement pour continuer à utiliser elm-app.'}
                </p>
                {subscription?.payment_note && (
                  <p className="text-xs text-content-primary mt-1 italic">{subscription.payment_note}</p>
                )}
              </div>
            </div>

            <button
              onClick={handleCheck} disabled={checking}
              className="shrink-0 flex items-center gap-1.5 text-xs text-content-secondary hover:text-content-primary transition-colors px-2 py-1 rounded-lg hover:bg-surface-hover"
            >
              {checking
                ? <Loader2 className="w-3.5 h-3.5 animate-spin" />
                : <RefreshCw className="w-3.5 h-3.5" />}
              Vérifier
            </button>
          </div>

          {(status === 'expired' || status === 'none') && user?.role !== 'livreur' && business
            && isPermissionFeatureEnabled('view_orders', business) && (
            <button type="button" onClick={() => router.push('/orders?tab=online')}
              className="btn-secondary w-full min-h-[44px] flex items-center justify-center gap-2">
              <Package className="w-4 h-4" /> Terminer mes commandes en cours
            </button>
          )}

          {expiringSoon && daysLeft !== null && (
            <div className="flex items-center gap-2 text-status-warning text-sm bg-badge-warning border border-status-warning/50 rounded-xl px-3 py-2.5">
              <AlertTriangle className="w-4 h-4 shrink-0" />
              <span>
                Votre abonnement expire dans{' '}
                <strong>{daysLeft} jour{daysLeft > 1 ? 's' : ''}</strong>. Pensez à le renouveler.
              </span>
            </div>
          )}
        </div>

        {/* -- Plan actuel (si actif) -- */}
        {status === 'active' && activePlan && (
          <div className="card p-5 space-y-4">
            <div className="flex items-start justify-between gap-4 flex-wrap">
              <div className="flex items-center gap-3">
                <div className="p-2.5 bg-brand-600/20 rounded-xl">
                  <Package className="w-5 h-5 text-content-brand" />
                </div>
                <div>
                  <p className="text-[11px] text-content-primary uppercase tracking-wider font-semibold">Plan actuel</p>
                  <p className="text-lg font-bold text-content-primary leading-none mt-0.5">{activePlan.label}</p>
                </div>
              </div>
              <div className="text-right">
                <p className="text-xl font-bold text-content-brand">
                  {activePlan.price.toLocaleString('fr-FR')}
                  <span className="text-sm font-normal text-content-secondary">
                    {' '}{displayCurrency(activePlan.currency)}/{activePlan.duration_days >= 300 ? 'an' : 'mois'}
                  </span>
                </p>
                {subscription?.activated_at && (
                  <p className="text-xs text-content-muted mt-0.5">
                    Activé le {format(new Date(subscription.activated_at), 'dd MMM yyyy', { locale: fr })}
                  </p>
                )}
              </div>
            </div>

            {expiresAt && (
              <div className={`flex items-center gap-2 text-sm px-3 py-2.5 rounded-xl border ${
                expiringSoon
                  ? 'bg-badge-warning border-status-warning/50 text-status-warning'
                  : 'bg-surface-input border-surface-border text-content-secondary'
              }`}>
                <Calendar className="w-4 h-4 shrink-0" />
                <span>
                  Expire le{' '}
                  <strong className={expiringSoon ? 'text-status-warning' : 'text-content-primary'}>
                    {format(expiresAt, 'dd MMMM yyyy', { locale: fr })}
                  </strong>
                  {daysLeft !== null && daysLeft >= 0 && (
                    <span className="text-content-primary ml-1">
                      -{daysLeft} jour{daysLeft > 1 ? 's' : ''} restant{daysLeft > 1 ? 's' : ''}
                    </span>
                  )}
                </span>
              </div>
            )}

            {activePlan.features.length > 0 && (
              <ul className="grid grid-cols-1 sm:grid-cols-2 gap-1.5 pt-1 border-t border-surface-border">
                {activePlan.features.map((f) => (
                  <li key={f} className="flex items-center gap-2 text-xs text-content-primary">
                    <CheckCircle className="w-3.5 h-3.5 text-status-success shrink-0" />
                    {f}
                  </li>
                ))}
              </ul>
            )}

            <button
              onClick={() => setShowRenew((v) => !v)}
              className="btn-secondary w-full flex items-center justify-center gap-2 text-sm h-10"
            >
              <RotateCcw className="w-4 h-4" />
              Renouveler / Changer de plan
              <ChevronDown className={`w-4 h-4 transition-transform ${showRenew ? 'rotate-180' : ''}`} />
            </button>
          </div>
        )}

        {/* -- Choix du plan -- */}
        {showPlanSelect && (
          <>
            <div>
              <div className="flex items-center justify-between mb-4 gap-4 flex-wrap">
                <h2 className="text-base font-bold text-content-primary">
                  {status === 'active' ? 'Renouveler / changer de plan' : 'Choisissez votre plan'}
                </h2>
                {hasAnnual && hasMonthly && (
                  <div className="flex items-center bg-surface-input border border-surface-border rounded-lg p-1 shrink-0">
                    {(['monthly', 'annual'] as const).map((p) => (
                      <button
                        key={p}
                        onClick={() => { setPeriod(p); setSelectedPlan(null); }}
                        className={`px-3 py-1.5 rounded-md text-xs font-semibold transition-colors
                          ${period === p ? 'bg-brand-600 text-content-primary' : 'text-content-secondary hover:text-content-primary'}`}
                      >
                        {p === 'monthly' ? 'Mensuel' : (
                          <span className="flex items-center gap-1">
                            Annuel
                            {annualSavingsLabel(allPlans) && (
                              <span className="text-status-success">{annualSavingsLabel(allPlans)}</span>
                            )}
                          </span>
                        )}
                      </button>
                    ))}
                  </div>
                )}
              </div>

              <div className={`grid grid-cols-1 gap-4 ${
                shownPlans.length === 1 ? 'max-w-sm' :
                shownPlans.length >= 4  ? 'sm:grid-cols-2 xl:grid-cols-4' :
                'sm:grid-cols-2'
              }`}>
                {shownPlans.map((plan) => {
                  const isAnnual     = plan.duration_days >= 300;
                  const monthlyEquiv = isAnnual ? Math.round(plan.price / 12) : null;
                  const savingsPct   = annualSavingsPercent(plan, allPlans);
                  return (
                    <button
                      key={plan.id}
                      onClick={() => setSelectedPlan(plan)}
                      className={`text-left p-5 rounded-2xl border transition-all relative
                        ${selectedPlan?.id === plan.id
                          ? 'border-brand-500 bg-badge-brand'
                          : 'border-surface-border hover:border-slate-500'}`}
                    >
                      {savingsPct !== null && (
                        <span className="absolute top-3 right-3 text-[10px] font-bold text-status-success bg-badge-success border border-status-success/40 px-1.5 py-0.5 rounded-full">
                          {formatSavings(savingsPct)}
                        </span>
                      )}
                      <p className="font-bold text-content-primary text-base">{plan.label}</p>
                      <p className="text-2xl font-bold text-content-brand mt-1">
                        {plan.price.toLocaleString('fr-FR')}{' '}
                        <span className="text-sm font-normal text-content-secondary">
                          {displayCurrency(plan.currency)}/{isAnnual ? 'an' : 'mois'}
                        </span>
                      </p>
                      {monthlyEquiv && (
                        <p className="text-xs text-content-primary mt-0.5">
                          soit {monthlyEquiv.toLocaleString('fr-FR')} {displayCurrency(plan.currency)}/mois
                        </p>
                      )}
                      <ul className="mt-3 space-y-1">
                        {plan.features.map((f) => (
                          <li key={f} className="flex items-center gap-2 text-xs text-content-primary">
                            <CheckCircle className="w-3.5 h-3.5 text-status-success shrink-0" />
                            {f}
                          </li>
                        ))}
                      </ul>
                    </button>
                  );
                })}
              </div>
            </div>

            <div className="card p-5 space-y-5">
              {selectedPlan && (
                <div className="flex items-center justify-between text-sm px-4 py-3 bg-surface-input rounded-xl border border-surface-border">
                  <span className="text-content-secondary">Plan sélectionné</span>
                  <span className="font-bold text-content-primary">
                    {selectedPlan.label}
                    {' -'}
                    {selectedPlan.price.toLocaleString('fr-FR')} {displayCurrency(selectedPlan.currency)}
                  </span>
                </div>
              )}

              {business && selectedPlan ? (
                <>
                  <div>
                    <h3 className="text-sm font-bold text-content-primary">
                      {ENABLED_LOOV_OPERATORS.length === 1 ? `Payer avec ${ENABLED_LOOV_OPERATORS[0].label}` : 'Payer par mobile money'}
                    </h3>
                    <p className="text-xs text-content-secondary mt-0.5">
                      Activation immédiate dès la validation sur votre téléphone
                      {status === 'active' ? ' — les jours restants sont conservés.' : '.'}
                    </p>
                  </div>
                  <MobileMoneyPayment
                    key={selectedPlan.id}
                    businessId={business.id}
                    plan={selectedPlan}
                    defaultPhone={business.phone}
                    onActivated={handlePaid}
                  />
                </>
              ) : (
                <p className="text-sm text-content-secondary">Choisissez un plan ci-dessus pour le régler.</p>
              )}

              <div className="pt-4 border-t border-surface-border text-center space-y-2">
                {submitError && <p className="text-sm text-status-error">{submitError}</p>}
                <button
                  onClick={handleSubmit}
                  disabled={!selectedPlan || submitting}
                  className="inline-flex items-center gap-2 h-11 px-3 text-xs text-content-secondary hover:text-content-primary underline underline-offset-2 disabled:opacity-50"
                >
                  {submitting ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : <Send className="w-3.5 h-3.5" />}
                  {submitting ? 'Envoi en cours…' : 'Payer autrement (virement, espèces) : être contacté par notre équipe'}
                </button>
              </div>
            </div>
          </>
        )}

        {/* -- Confirmation envoi -- */}
        {step === 'sent' && (
          <div className="card p-8 flex flex-col items-center gap-4 text-center">
            <div className="w-16 h-16 rounded-full bg-badge-success border border-status-success flex items-center justify-center">
              <CheckCircle className="w-8 h-8 text-status-success" />
            </div>
            <div>
              <p className="text-lg font-bold text-content-primary">Demande envoyée !</p>
              <p className="text-sm text-content-secondary mt-1">
                Notre équipe vous contactera très prochainement pour finaliser votre abonnement.
              </p>
            </div>
            <button onClick={() => setStep('form')} className="btn-secondary text-sm">
              Modifier ma demande
            </button>
          </div>
        )}

        {/* -- Abonnements payés / factures -- */}
        <div className="space-y-3">
          <div className="flex items-center justify-between">
            <h2 className="text-sm font-bold text-content-secondary uppercase tracking-wider">
              Abonnements payés
            </h2>
            {invoices && invoices.length > 0 && (
              <span className="text-xs text-content-muted">
                {invoices.length} facture{invoices.length > 1 ? 's' : ''}
              </span>
            )}
          </div>

          {invoices === null ? (
            <div className="card p-6 flex items-center gap-3 text-sm text-status-error">
              <AlertTriangle className="w-5 h-5 shrink-0" />
              Impossible de charger vos factures. Réessayez dans un instant.
            </div>
          ) : invoices.length === 0 ? (
            <div className="card p-10 flex flex-col items-center gap-3 text-center">
              <Receipt className="w-8 h-8 text-content-muted" />
              <p className="text-content-primary text-sm">Aucun paiement enregistré</p>
              <p className="text-xs text-content-muted max-w-xs">
                Vos factures apparaîtront ici dès que notre équipe aura activé votre abonnement.
              </p>
            </div>
          ) : (
            <div className="card divide-y divide-surface-border">
              {invoices.map((inv) => (
                <div key={inv.id} className="p-4 flex items-center gap-4">
                  <div className="flex-1 min-w-0 space-y-1">
                    <div className="flex items-center gap-2 flex-wrap">
                      <p className="text-sm font-semibold text-content-primary">{inv.plan_label}</p>
                      <span className="text-[11px] font-mono text-content-muted">{inv.invoice_number}</span>
                    </div>
                    <p className="text-xs text-content-secondary">
                      Du {format(new Date(inv.period_start), 'dd MMM yyyy', { locale: fr })}
                      {' au '}
                      {format(new Date(inv.period_end), 'dd MMM yyyy', { locale: fr })}
                    </p>
                  </div>
                  <p className="text-sm font-bold text-content-primary whitespace-nowrap">
                    {formatCurrency(inv.amount, inv.currency)}
                  </p>
                  <button
                    onClick={() => handleDownload(inv)}
                    disabled={downloading === inv.id}
                    className="btn-secondary shrink-0 h-11 px-3 flex items-center gap-2 text-sm"
                    title={`Télécharger la facture ${inv.invoice_number}`}
                  >
                    {downloading === inv.id
                      ? <Loader2 className="w-4 h-4 animate-spin" />
                      : <Download className="w-4 h-4" />}
                    <span className="hidden sm:inline">Facture</span>
                  </button>
                </div>
              ))}
            </div>
          )}
        </div>

        {/* -- Historique des demandes -- */}
        <div className="space-y-3">
          <div className="flex items-center justify-between">
            <h2 className="text-sm font-bold text-content-secondary uppercase tracking-wider">
              Historique des demandes
            </h2>
            {myRequests.length > 0 && (
              <span className="text-xs text-content-muted">
                {myRequests.length} demande{myRequests.length > 1 ? 's' : ''}
              </span>
            )}
          </div>

          {myRequests.length === 0 ? (
            <div className="card p-10 flex flex-col items-center gap-3 text-center">
              <FileText className="w-8 h-8 text-content-muted" />
              <p className="text-content-primary text-sm">Aucune demande enregistrée</p>
            </div>
          ) : (
            myRequests.map((req) => {
              const s = REQ_STATUS[req.status] ?? REQ_STATUS.pending;
              return (
                <div key={req.id} className="card p-4">
                  <div className="flex items-start gap-4">
                    <div className="flex-1 min-w-0 space-y-1.5">
                      {/* Plan name + price */}
                      <div className="flex items-center gap-2 flex-wrap">
                        <p className="text-sm font-semibold text-content-primary">{req.plan_label ?? '-'}</p>
                        {req.plan_price != null && req.plan_currency && (
                          <span className="text-xs font-medium text-content-brand bg-brand-600/10 border border-brand-600/20 px-2 py-0.5 rounded-full">
                            {req.plan_price.toLocaleString('fr-FR')} {displayCurrency(req.plan_currency)}
                          </span>
                        )}
                      </div>

                      {/* Dates */}
                      <div className="flex flex-wrap gap-x-4 gap-y-0 text-xs text-content-primary">
                        <span>
                          Demandé le{' '}
                          {format(new Date(req.created_at), 'dd MMM yyyy, HH:mm', { locale: fr })}
                        </span>
                        {req.processed_at && (
                          <span>
                            Traité le{' '}
                            {format(new Date(req.processed_at), 'dd MMM yyyy', { locale: fr })}
                          </span>
                        )}
                      </div>

                      {/* Rejection note */}
                      {req.note && req.status === 'rejected' && (
                        <p className="text-xs text-status-error italic">Motif : {req.note}</p>
                      )}
                    </div>

                    <span className={`shrink-0 text-xs font-semibold px-2.5 py-1 rounded-full border ${s.bg} ${s.text} ${s.border}`}>
                      {s.label}
                    </span>
                  </div>
                </div>
              );
            })
          )}
        </div>
      </div>
    </div>
  );
}


