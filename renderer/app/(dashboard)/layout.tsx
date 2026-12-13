'use client';

import { useEffect, useRef, useState } from 'react';
import { useRouter, usePathname } from 'next/navigation';
import { useAuthStore } from '@/store/auth';
import { useSubscriptionStore } from '@/store/subscription';
import { usePermissionsStore } from '@/store/permissions';
import { Sidebar, MobileTopBar, MobileBottomNav } from '@/components/shared/Sidebar';
import { TrialBanner } from '@/components/shared/TrialBanner';
import { InactivityGuard } from '@/components/shared/InactivityGuard';
import { CommandPalette } from '@/components/shared/CommandPalette';
import { Loader2 } from 'lucide-react';
import { useRealtimeSync } from '@/hooks/useRealtimeSync';
import { useAlertCleanup } from '@/hooks/useAlertCleanup';
import { NAV_ITEMS } from '@/lib/nav-config';
import { checkPermission, isPermissionFeatureEnabled } from '@/lib/permissions';
import { useNotificationStore } from '@/store/notifications';
import { getDefaultRoute } from '@/lib/getDefaultRoute';
import { NotificationBanner } from '@/components/shared/NotificationBanner';
import { StartupAlertsModal } from '@/components/shared/StartupAlertsModal';
import { WhatsNewModal } from '@/components/shared/WhatsNewModal';
import { ErrorBoundary } from '@/components/shared/ErrorBoundary';
import { updateStaffHeartbeat } from '@services/supabase/staff';
import { useSidebarStore } from '@/store/sidebar';
import { AssistantWidget } from '@/components/shared/AssistantWidget';

function MobileLayout({ children }: { children: React.ReactNode }) {
  const setDrawerOpen = useSidebarStore(s => s.setDrawerOpen);
  return (
    <div className="flex h-screen overflow-hidden">
      <InactivityGuard />
      <CommandPalette />
      <Sidebar />
      <div className="flex-1 flex flex-col overflow-hidden min-w-0">
        <MobileTopBar onMenuOpen={() => setDrawerOpen(true)} />
        <NotificationBanner />
        <StartupAlertsModal />
        <WhatsNewModal />
        <TrialBanner />
        <main className="flex-1 min-h-0 overflow-hidden flex flex-col">
          <ErrorBoundary section="dashboard">
            {children}
          </ErrorBoundary>
        </main>
        <MobileBottomNav />
      </div>
      <AssistantWidget />
    </div>
  );
}

export default function DashboardLayout({ children }: { children: React.ReactNode }) {
  const { user, isLoading, business, businesses } = useAuthStore();
  const isSuperAdmin = (user as { is_superadmin?: boolean } | null)?.is_superadmin ?? false;
  const { setOverrides, reset: resetPermissions } = usePermissionsStore();
  useRealtimeSync();
  // Alertes « Nouvelle commande » / rendez-vous déjà traitées : fermées
  useAlertCleanup(!!business);
  const { effectiveStatus, loaded: subLoaded, unavailable: subUnavailable, subscription } = useSubscriptionStore();
  const router   = useRouter();
  const pathname = usePathname();
  const isOnline = typeof navigator !== 'undefined' ? navigator.onLine : true;

  // Heartbeat pour le pointage staff (toutes les 10 minutes)
  useEffect(() => {
    if (!business?.id || !user?.id) return;
    
    // Premier appel immédiat
    updateStaffHeartbeat(business.id, user.id);

    const interval = setInterval(() => {
      updateStaffHeartbeat(business.id, user.id);
    }, 10 * 60 * 1000); // 10 minutes

    return () => clearInterval(interval);
  }, [business?.id, user?.id]);

  const [offlineCheck, setOfflineCheck] = useState<{ allowed: boolean; status: string; reason?: string } | null>(null);
  // Page refusée déjà signalée (l'effet de garde peut repasser avant la redirection)
  const blockedNoticeRef = useRef<string | null>(null);

  // Empêche la molette de changer la valeur des inputs numériques
  useEffect(() => {
    const prevent = (e: WheelEvent) => {
      if ((e.target as HTMLElement)?.tagName === 'INPUT' &&
          (e.target as HTMLInputElement).type === 'number') {
        (e.target as HTMLInputElement).blur();
      }
    };
    document.addEventListener('wheel', prevent, { passive: true });
    return () => document.removeEventListener('wheel', prevent);
  }, []);

  // Load per-member permission overrides when user + business are known
  useEffect(() => {
    // Repartir des valeurs par défaut du rôle : sinon les droits de
    // l'établissement précédent restent actifs pendant le chargement (ou pour
    // toujours si celui-ci échoue).
    resetPermissions();
    if (!user?.id || !business?.id) return;
    let cancelled = false;
    const businessId = business.id;
    import('@services/supabase/permissions')
      .then(({ getMyPermissions }) => getMyPermissions(businessId))
      .then((overrides) => { if (!cancelled) setOverrides(overrides); })
      .catch(() => { /* permissions stay at role defaults */ });
    return () => { cancelled = true; };
  }, [user?.id, business?.id]); // eslint-disable-line react-hooks/exhaustive-deps

  // Vérification offline via IPC quand pas de connexion
  useEffect(() => {
    if (isOnline || !business?.id || !window.electronAPI?.invoke) return;
    window.electronAPI.invoke('subscription:check', business.id)
      .then((res: unknown) => {
        const r = res as { success: boolean; data?: { allowed: boolean; status: string; reason?: string } };
        if (r.success && r.data) setOfflineCheck(r.data);
      })
      .catch(() => { /* silencieux */ });
  }, [isOnline, business?.id]);

  useEffect(() => {
    if (isLoading || !subLoaded) return;
    if (!user) { router.replace('/login'); return; }

    // Le superadmin n'a pas accès au dashboard POS
    if (isSuperAdmin) { router.replace('/backoffice'); return; }

    // Compte sans aucun établissement (inscrit depuis l'app avec email à confirmer,
    // ou création interrompue) : pas d'abonnement possible → le créer, plutôt que
    // l'impasse « Accès expiré » de /billing
    if (isOnline && !business && businesses.length === 0) {
      router.replace('/onboarding');
      return;
    }

    let status: string;

    if (!isOnline && offlineCheck) {
      // Mode offline : utiliser la vérification sécurisée depuis le processus principal
      if (!offlineCheck.allowed) {
        router.replace('/billing');
        return;
      }
      status = offlineCheck.status;
    } else {
      // Mode online : utiliser le store normal
      status = effectiveStatus();
    }

    // Abonnement illisible (réseau, erreur serveur) : statut inconnu, pas
    // « aucun abonnement » — ne pas renvoyer un client payant vers /billing.
    const statusUnknown = status === 'none' && subUnavailable && !subscription;
    const needsBilling = !statusUnknown && (status === 'expired' || status === 'none') && pathname !== '/billing';
    if (needsBilling) {
      router.replace('/billing');
      return;
    }

    // Protection des routes par permission
    const currentNavItem = NAV_ITEMS.find((item) => pathname.startsWith(item.href));
    if (currentNavItem?.permission) {
      const { overrides, } = usePermissionsStore.getState();
      // Read business from store at call time to avoid stale closure issues;
      // using business?.id in deps prevents spurious re-runs on reference-only changes.
      const currentBusiness = useAuthStore.getState().business;
      const hasAccess = checkPermission(user.role, currentNavItem.permission, overrides, currentBusiness);
      if (hasAccess) blockedNoticeRef.current = null;
      if (!hasAccess && currentBusiness) {
        const defaultRoute = getDefaultRoute(user.role, currentBusiness, overrides);
        if (defaultRoute !== pathname) {
          // Dire pourquoi on change de page : sans message, un lien vers un
          // module absent (onboarding, bandeau, lien partagé) semblait cassé.
          if (blockedNoticeRef.current !== pathname) {
            blockedNoticeRef.current = pathname;
            useNotificationStore.getState().warning(
              isPermissionFeatureEnabled(currentNavItem.permission, currentBusiness)
                ? `Vous n'avez pas accès à « ${currentNavItem.label} ». Demandez l'accès à un responsable.`
                : `« ${currentNavItem.label} » n'est pas activé pour votre établissement.`,
            );
          }
          router.replace(defaultRoute);
        }
      }
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, isLoading, isSuperAdmin, subLoaded, subUnavailable, subscription, pathname, effectiveStatus, router, isOnline, offlineCheck, business?.id, businesses.length]);

  // MobileLayout est monté dès le premier rendu — le sidebar ne disparaît jamais,
  // même lors d'un rechargement complet ou d'une vérification d'auth en cours.
  // Le spinner s'affiche dans la zone de contenu uniquement, pas à la place du layout entier.
  return (
    <MobileLayout>
      {isLoading ? (
        <div className="flex-1 flex items-center justify-center">
          <Loader2 className="w-8 h-8 animate-spin text-brand-500" />
        </div>
      ) : user ? children : null}
    </MobileLayout>
  );
}
