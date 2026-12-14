'use client';

import { useEffect } from 'react';
import { useRouter } from 'next/navigation';
import { SkeletonRows } from '@/components/ui';
import { getDefaultRoute } from '@/lib/getDefaultRoute';
import { useAuthStore } from '@/store/auth';
import { usePermissionsStore } from '@/store/permissions';

/**
 * Adresse stable du tableau de bord (notifications écrites par ELM, accès refusé au
 * backoffice) : ouvre la première page accessible à l'utilisateur, comme après connexion.
 */
export default function DashboardPage() {
  const router = useRouter();
  const { user, business } = useAuthStore();
  const { overrides } = usePermissionsStore();

  useEffect(() => {
    if (user && business) router.replace(getDefaultRoute(user.role, business, overrides));
  }, [user, business, overrides, router]);

  return <div className="p-6"><SkeletonRows /></div>;
}
