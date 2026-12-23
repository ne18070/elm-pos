'use client';

import { usePathname, useRouter } from 'next/navigation';
import { Clock, Zap, AlertTriangle } from 'lucide-react';
import { useSubscriptionStore } from '@/store/subscription';
import { useAuthStore } from '@/store/auth';
import { isOpenWhenExpired } from '@/lib/expired-access';

export function TrialBanner() {
  const router = useRouter();
  const pathname = usePathname();
  const isLivreur = useAuthStore((s) => s.user?.role === 'livreur');
  const { effectiveStatus, trialDaysRemaining, loaded } = useSubscriptionStore();

  // Attendre que le chargement soit terminé pour éviter un flash
  if (!loaded) return null;

  const status = effectiveStatus();
  const days   = trialDaysRemaining();

  // Abonnement actif → aucune bannière
  if (status === 'active') return null;

  // Aucun abonnement trouvé → alerte discrète
  if (status === 'none') {
    return (
      <div className="flex items-center justify-between px-4 py-2 text-xs font-medium bg-surface-card/60 border-b border-surface-border text-content-secondary">
        <div className="flex items-center gap-2">
          <AlertTriangle className="w-3.5 h-3.5 shrink-0" />
          Aucun abonnement actif
        </div>
        <button
          onClick={() => router.push('/billing')}
          className="flex items-center gap-1 px-3 py-1 rounded-lg text-xs font-semibold bg-surface-input hover:bg-surface-hover text-content-primary border border-surface-border transition-colors"
        >
          <Zap className="w-3 h-3" />
          S'abonner
        </button>
      </div>
    );
  }

  // Expiré : seules les commandes en cours restent ouvertes (le layout renvoie le reste
  // à /billing). Le livreur termine ses livraisons : l'abonnement ne le regarde pas.
  if (status === 'expired') {
    if (isLivreur || !pathname || !isOpenWhenExpired(pathname)) return null;
    return (
      <div className="flex items-center justify-between gap-3 px-4 py-2 text-xs font-medium bg-badge-error border-b border-status-error/30 text-status-error">
        <div className="flex items-center gap-2 min-w-0">
          <AlertTriangle className="w-3.5 h-3.5 shrink-0" />
          Abonnement expiré : terminez vos commandes en cours. Les clients ne peuvent plus en passer en ligne.
        </div>
        <button
          onClick={() => router.push('/billing')}
          className="flex items-center gap-1 px-3 py-1 min-h-[44px] rounded-lg text-xs font-semibold bg-status-error hover:bg-status-error/80 text-white transition-colors shrink-0"
        >
          <Zap className="w-3 h-3" />
          Renouveler
        </button>
      </div>
    );
  }

  // Période d'essai en cours
  const urgent   = days <= 2;
  const isFirst  = days >= 29; // Premiers jours de l'essai (1 mois) → message d'accueil

  return (
    <div className={`flex items-center justify-between px-4 py-2 text-xs font-medium
      ${urgent
        ? 'bg-badge-error border-b border-status-error/30 text-status-error'
        : 'bg-badge-warning border-b border-status-warning/30 text-status-warning'}`}
    >
      <div className="flex items-center gap-2">
        <Clock className="w-3.5 h-3.5 shrink-0" />
        {isFirst
          ? `Bienvenue ! Votre essai gratuit d'un mois a commencé.`
          : days === 0
            ? 'Votre essai gratuit expire aujourd\'hui'
            : days === 1
              ? 'Votre essai expire demain. Abonnez-vous via Wave pour ne pas perdre l\'accès.'
              : `Essai gratuit — ${days} jour${days > 1 ? 's' : ''} restant${days > 1 ? 's' : ''}`}
      </div>
      <button
        onClick={() => router.push('/billing')}
        className={`flex items-center gap-1 px-3 py-1 rounded-lg text-xs font-semibold transition-colors
          ${urgent
            ? 'bg-status-error hover:bg-status-error/80 text-white'
            : 'bg-status-warning hover:bg-status-warning/80 text-white'}`}
      >
        <Zap className="w-3 h-3" />
        {isFirst ? 'Voir les plans' : 'S\'abonner'}
      </button>
    </div>
  );
}
