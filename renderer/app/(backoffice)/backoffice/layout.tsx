'use client';

import React, { useState, useEffect, useRef } from 'react';
import Link from 'next/link';
import { usePathname, useRouter } from 'next/navigation';
import {
  LayoutDashboard, Layers, Users, CreditCard,
  Settings, Megaphone, LogOut, ChevronLeft,
  ChevronRight, Search, Bell, BarChart2, Smartphone,
  Command, HelpCircle, Loader2, ShieldAlert, History, UserRound, Menu, X,
  type LucideIcon,
} from 'lucide-react';
import { cn } from '@/lib/utils';
import { useAuthStore } from '@/store/auth';
import { supabase } from '@/lib/supabase';
import { getSubscriptionRequests, getPublicSubscriptionRequests } from '@services/supabase/subscriptions';
import { getAllTicketsAdmin, getPendingAccountDeletionRequests } from '@services/supabase/support';
import { countOpenContentReports } from '@services/supabase/moderation';
import { countReviewsToModerate } from '@services/supabase/reviews';
import { countAdminProblems } from '@services/supabase/order-problems';
import { CommandPalette } from '@/components/ui/CommandPalette';
import { BACKOFFICE_COUNTS_EVENT } from '@/lib/backoffice-counts';

interface NavItem {
  label: string;
  href: string;
  icon: LucideIcon;
  badge?: number;
}

interface NavGroup {
  /** Absent pour le tableau de bord, seul en tête du menu */
  title?: string;
  items: NavItem[];
}

export default function BackofficeLayout({ children }: { children: React.ReactNode }) {
  const pathname = usePathname();
  const router = useRouter();
  const { user, clear, isLoading } = useAuthStore();
  const isSuperadmin = !!user?.is_superadmin;
  /** Ordinateur : menu large ou réduit aux icônes */
  const [isSidebarOpen, setIsSidebarOpen] = useState(true);
  /** Téléphone : menu en tiroir, ouvert par ☰ */
  const [isDrawerOpen, setIsDrawerOpen] = useState(false);
  const menuButtonRef = useRef<HTMLButtonElement>(null);
  const closeButtonRef = useRef<HTMLButtonElement>(null);
  const [pendingCount, setPendingCount] = useState(0);
  const [supportCount, setSupportCount] = useState(0);
  const [reportCount, setReportCount] = useState(0);
  const [problemCount, setProblemCount] = useState(0);
  const [isCommandPaletteOpen, setIsCommandPaletteOpen] = useState(false);

  async function handleLogout() {
    await supabase.auth.signOut();
    clear();
    router.push('/login');
  }

  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.key === 'k' && (e.metaKey || e.ctrlKey)) {
        e.preventDefault();
        setIsCommandPaletteOpen((open) => !open);
      }
    };
    document.addEventListener('keydown', down);
    return () => document.removeEventListener('keydown', down);
  }, []);

  useEffect(() => { setIsDrawerOpen(false); }, [pathname]);

  useEffect(() => {
    if (!isDrawerOpen) return;
    const menuButton = menuButtonRef.current;
    closeButtonRef.current?.focus();
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setIsDrawerOpen(false); };
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('keydown', onKey);
      menuButton?.focus();
    };
  }, [isDrawerOpen]);

  useEffect(() => {
    // Sans session, AuthProvider redirige vers /login ; ici on écarte les non-superadmins
    if (!isLoading && user && !user.is_superadmin) {
      router.replace('/dashboard');
    }
  }, [isLoading, user, router]);

  useEffect(() => {
    if (!isSuperadmin) return;
    const refresh = () => Promise.all([
      getSubscriptionRequests().catch(() => []),
      getPublicSubscriptionRequests().catch(() => []),
      getAllTicketsAdmin().catch(() => []),
      countOpenContentReports().catch(() => 0),
      getPendingAccountDeletionRequests().catch(() => []),
      countReviewsToModerate().catch(() => 0),
      countAdminProblems().catch(() => 0),
    ]).then(([reqs, pub, tickets, reports, deletions, reviewReports, problems]) => {
      setPendingCount(
        reqs.filter((r) => r.status === 'pending').length +
        pub.filter((r) => r.status === 'pending').length
      );
      setSupportCount(tickets.filter(t => t.status === 'open').length + deletions.length);
      setReportCount(reports + reviewReports);
      setProblemCount(problems);
    });
    refresh();
    // Une page qui traite un élément (modération…) demande la mise à jour des badges
    window.addEventListener(BACKOFFICE_COUNTS_EVENT, refresh);
    return () => window.removeEventListener(BACKOFFICE_COUNTS_EVENT, refresh);
  }, [isSuperadmin]);

  const navGroups: NavGroup[] = [
    { items: [{ label: 'Tableau de bord', href: '/backoffice', icon: LayoutDashboard }] },
    {
      title: 'Clients',
      items: [
        { label: 'Demandes', href: '/backoffice/demandes', icon: Users, badge: pendingCount },
        { label: 'Organisations', href: '/backoffice/structures', icon: Layers },
        { label: 'Marketing', href: '/backoffice/marketing', icon: Megaphone },
      ],
    },
    {
      title: 'Facturation',
      items: [
        { label: 'Abonnements', href: '/backoffice/abonnements', icon: CreditCard },
        { label: 'Mobile Money', href: '/backoffice/paiements', icon: Smartphone },
        { label: 'Plans & Tarifs', href: '/backoffice/plans', icon: BarChart2 },
      ],
    },
    {
      title: 'App mobile',
      items: [
        { label: 'Utilisateurs de l’app', href: '/backoffice/utilisateurs', icon: UserRound },
        { label: 'Notifications', href: '/backoffice/notifications', icon: Bell },
        { label: 'Modération', href: '/backoffice/moderation', icon: ShieldAlert, badge: reportCount },
      ],
    },
    {
      title: 'Assistance',
      items: [
        { label: 'Support Client', href: '/backoffice/support', icon: HelpCircle, badge: supportCount },
        { label: 'Suivi & litiges', href: '/backoffice/suivi', icon: History, badge: problemCount },
      ],
    },
    {
      title: 'Système',
      items: [
        { label: 'Paramètres', href: '/backoffice/settings', icon: Settings },
      ],
    },
  ];
  const currentPage = navGroups.flatMap((g) => g.items).find((i) => i.href === pathname)?.label ?? 'Backoffice';
  const hasPending = pendingCount + supportCount + reportCount + problemCount > 0;

  // Rien du backoffice n'est rendu tant que le rôle superadmin n'est pas confirmé
  if (!isSuperadmin) {
    return (
      <div className="flex h-dvh items-center justify-center bg-surface">
        <Loader2 className="w-8 h-8 animate-spin text-content-brand" />
      </div>
    );
  }

  return (
    <div className="flex h-dvh bg-surface overflow-hidden">
      {isDrawerOpen && (
        <div className="fixed inset-0 z-40 bg-black/60 md:hidden" onClick={() => setIsDrawerOpen(false)} aria-hidden="true" />
      )}

      {/* Menu : tiroir sur téléphone, colonne repliable à partir de md */}
      <aside
        id="backoffice-menu"
        className={cn(
          'bg-surface-card border-r border-surface-border flex flex-col shrink-0 transition-[transform,width] duration-300',
          'fixed inset-y-0 left-0 z-50 w-72 max-w-[85vw] md:static md:z-30 md:visible md:translate-x-0',
          isDrawerOpen ? 'translate-x-0' : 'invisible -translate-x-full',
          isSidebarOpen ? 'md:w-64' : 'md:w-20',
        )}
      >
        <div className={cn('p-4 flex items-center justify-between gap-2', !isSidebarOpen && 'md:justify-center')}>
          <div className={cn('flex items-center gap-3 min-w-0', !isSidebarOpen && 'md:hidden')}>
            <div className="w-12 h-12 rounded-lg bg-white flex items-center justify-center shrink-0">
              <img src="/logo.png" alt="ELM" className="w-full h-full object-contain" />
            </div>
            <span className="text-content-primary font-black tracking-tight text-sm whitespace-nowrap">BACKOFFICE</span>
          </div>
          <button
            ref={closeButtonRef}
            type="button"
            onClick={() => setIsDrawerOpen(false)}
            aria-label="Fermer le menu"
            className="md:hidden w-11 h-11 flex items-center justify-center rounded-xl hover:bg-surface-input text-content-secondary"
          >
            <X className="w-5 h-5" />
          </button>
          <button
            type="button"
            onClick={() => setIsSidebarOpen(!isSidebarOpen)}
            aria-label={isSidebarOpen ? 'Réduire le menu' : 'Agrandir le menu'}
            aria-expanded={isSidebarOpen}
            className="hidden md:flex w-11 h-11 items-center justify-center rounded-lg hover:bg-surface-input text-content-muted transition-colors"
          >
            {isSidebarOpen ? <ChevronLeft className="w-4 h-4" /> : <ChevronRight className="w-4 h-4" />}
          </button>
        </div>

        <nav aria-label="Menu du backoffice" className="flex-1 px-4 pb-4 overflow-y-auto">
          {navGroups.map((group, index) => (
            <div key={group.title ?? 'accueil'} className={cn(index > 0 && 'mt-4 can-hover:mt-2')}>
              {group.title && (
                <>
                  <p className={cn('px-3 pb-1 text-xs font-bold text-content-muted', !isSidebarOpen && 'md:hidden')}>
                    {group.title}
                  </p>
                  {!isSidebarOpen && <hr className="hidden md:block border-surface-border mb-3" />}
                </>
              )}
              <ul className="space-y-1 can-hover:space-y-0">
                {group.items.map((item) => {
                  const isActive = pathname === item.href;
                  const badge = item.badge ?? 0;
                  return (
                    <li key={item.href}>
                      <Link
                        href={item.href}
                        onClick={() => setIsDrawerOpen(false)}
                        aria-current={isActive ? 'page' : undefined}
                        title={isSidebarOpen ? undefined : item.label}
                        className={cn(
                          'flex items-center gap-3 px-3 min-h-11 can-hover:min-h-9 rounded-xl transition-colors group relative',
                          isActive
                            ? 'bg-brand-600 text-white'
                            : 'text-content-secondary hover:text-content-primary hover:bg-surface-input',
                        )}
                      >
                        <item.icon className={cn('w-5 h-5 shrink-0', isActive ? 'text-white' : 'text-content-muted group-hover:text-content-primary')} />
                        <span className={cn('text-sm font-bold truncate flex-1', !isSidebarOpen && 'md:sr-only')}>{item.label}</span>
                        {badge > 0 && (
                          <span
                            aria-label={`${badge} à traiter`}
                            className={cn(
                              'flex items-center justify-center min-w-[20px] h-5 px-1 rounded-full text-[10px] font-black bg-status-error text-white shrink-0',
                              !isSidebarOpen && 'md:absolute md:top-1 md:right-1',
                            )}
                          >
                            {badge > 9 ? '9+' : badge}
                          </span>
                        )}
                      </Link>
                    </li>
                  );
                })}
              </ul>
            </div>
          ))}
        </nav>

        <div className="px-4 py-2 border-t border-surface-border">
          <button
            type="button"
            onClick={handleLogout}
            title={isSidebarOpen ? undefined : 'Déconnexion'}
            className="w-full flex items-center gap-3 px-3 min-h-11 rounded-xl text-content-secondary hover:text-status-error hover:bg-badge-error transition-colors group"
          >
            <LogOut className="w-5 h-5 shrink-0 text-content-muted group-hover:text-status-error" />
            <span className={cn('text-sm font-bold', !isSidebarOpen && 'md:sr-only')}>Déconnexion</span>
          </button>
        </div>
      </aside>

      {/* Main Content */}
      <div className="flex-1 min-w-0 flex flex-col overflow-hidden relative">
        {/* Top Header */}
        <header className="h-16 border-b border-surface-border bg-surface/50 backdrop-blur-xl flex items-center justify-between gap-2 px-3 md:px-8 z-20 shrink-0">
          <div className="flex items-center gap-2 md:gap-4 flex-1 min-w-0">
            <button
              ref={menuButtonRef}
              type="button"
              onClick={() => setIsDrawerOpen(true)}
              aria-label={hasPending ? 'Ouvrir le menu, des éléments sont à traiter' : 'Ouvrir le menu'}
              aria-expanded={isDrawerOpen}
              aria-controls="backoffice-menu"
              className="md:hidden relative w-11 h-11 shrink-0 flex items-center justify-center rounded-xl hover:bg-surface-input text-content-primary"
            >
              <Menu className="w-5 h-5" />
              {hasPending && <span className="absolute top-2 right-2 w-2.5 h-2.5 rounded-full bg-status-error" />}
            </button>
            <span className="md:hidden text-sm font-bold text-content-primary truncate">{currentPage}</span>
            <div className="relative max-w-md w-full hidden md:block">
              <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-content-muted" />
              <input 
                type="text" 
                placeholder="Recherche globale... (Ctrl+K)" 
                className="w-full bg-surface-input/50 border-none focus:ring-1 focus:ring-brand-500/50 rounded-xl pl-10 h-10 text-sm transition-all cursor-pointer"
                readOnly
                onClick={() => setIsCommandPaletteOpen(true)}
              />
              <div className="absolute right-3 top-1/2 -translate-y-1/2 flex items-center gap-0.5 px-1.5 py-0.5 rounded border border-surface-border bg-surface text-[10px] font-black text-content-muted">
                <Command className="w-2.5 h-2.5" />
                <span>K</span>
              </div>
            </div>
          </div>

          <div className="flex items-center gap-2 md:gap-4 shrink-0">
            <button
              type="button"
              onClick={() => setIsCommandPaletteOpen(true)}
              aria-label="Rechercher"
              className="md:hidden w-11 h-11 flex items-center justify-center rounded-xl hover:bg-surface-input text-content-secondary"
            >
              <Search className="w-5 h-5" />
            </button>
            <div className="hidden md:flex flex-col items-end mr-2">
              <span className="text-xs font-black text-content-primary leading-none">{user?.full_name}</span>
              <span className="text-[10px] font-bold text-content-brand uppercase tracking-widest mt-1">Super Admin</span>
            </div>
            <div className="w-10 h-10 rounded-2xl bg-surface-input border border-surface-border flex items-center justify-center shadow-inner overflow-hidden">
              <span className="text-sm font-black text-content-muted">{user?.full_name?.charAt(0).toUpperCase()}</span>
            </div>
          </div>
        </header>

        {/* Page Content */}
        <main className="flex-1 overflow-y-auto relative no-scrollbar">
          {children}
        </main>

        <CommandPalette isOpen={isCommandPaletteOpen} onClose={() => setIsCommandPaletteOpen(false)} />
      </div>
    </div>
  );
}
