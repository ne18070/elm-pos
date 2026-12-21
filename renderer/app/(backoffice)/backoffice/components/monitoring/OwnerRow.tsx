'use client';

import { useState } from 'react';
import { AlertTriangle, ChevronDown, Settings, Trash2 } from 'lucide-react';
import type { BusinessMonitorRow } from '@services/supabase/monitoring';
import { cn } from '@/lib/utils';
import { SlugBadge } from '../SlugBadge';
import { groupExpiry, type OwnerGroup } from './owner-groups';

function fmtDate(dateStr: string | null) {
  if (!dateStr) return '-';
  return new Date(dateStr).toLocaleDateString('fr-FR', { day: '2-digit', month: 'short', year: '2-digit' });
}

const STATUS_STYLE: Record<string, string> = {
  active:  'text-status-success bg-badge-success border-status-success',
  trial:   'text-status-warning bg-badge-warning border-status-warning',
  expired: 'text-status-error bg-badge-error border-status-error',
};
const STATUS_LABEL: Record<string, string> = { active: 'Actif', trial: 'Essai', expired: 'Expiré' };

/** Un compte client, dépliable sur ses établissements. */
export function OwnerRow({
  group,
  onConfigClick,
  onDeleteClick,
  duplicatedSlugs,
}: {
  group:         OwnerGroup;
  onConfigClick: (row: BusinessMonitorRow) => void;
  onDeleteClick: (group: OwnerGroup) => void;
  duplicatedSlugs: Set<string>;
}) {
  const [expanded, setExpanded] = useState(false);

  const { status: st, date: expiry, days, expiringSoon } = groupExpiry(group);

  const totalOrders30d = group.businesses.reduce((s, b) => s + b.orders_30d, 0);
  const totalProducts  = group.businesses.reduce((s, b) => s + b.products_count, 0);

  return (
    <div className={cn('rounded-xl border overflow-hidden transition-colors', expiringSoon ? 'border-status-warning bg-badge-warning' : 'border-surface-border bg-surface-card')}>
      {/* Header — relative scoped ici pour que le bouton delete reste centré sur cette ligne seulement */}
      <div className="relative">
        <button
          onClick={() => setExpanded((v) => !v)}
          className="w-full flex items-center gap-4 px-4 py-3 pr-10 hover:bg-surface-hover transition-colors text-left"
        >
          {/* Expand icon */}
          <ChevronDown className={cn('w-4 h-4 text-content-secondary shrink-0 transition-transform', expanded && 'rotate-180')} />

          {/* Owner info */}
          <div className="flex-1 min-w-0">
            <p className="text-sm font-semibold text-content-primary truncate">
              {expiringSoon && <AlertTriangle className="w-3.5 h-3.5 text-status-warning inline mr-1.5 -mt-0.5" />}
              {group.owner_name ?? '-'}
            </p>
            <p className="text-xs text-content-muted truncate">{group.owner_email ?? ''}</p>
          </div>

          {/* Plan + status */}
          <div className="hidden sm:flex items-center gap-2 shrink-0">
            <span className="text-xs text-content-secondary">{group.plan_label ?? '-'}</span>
            <span className={cn('inline-flex items-center px-2 py-0.5 rounded-full text-xs border', STATUS_STYLE[st])}>
              {STATUS_LABEL[st]}
            </span>
          </div>

          {/* Expiry */}
          <div className="hidden md:block text-xs shrink-0">
            <span className={expiringSoon ? 'text-status-warning font-medium' : 'text-content-muted'}>
              {fmtDate(expiry)}
              {expiringSoon && days !== null && <span className="ml-1">({days}j)</span>}
            </span>
          </div>

          {/* Quick stats */}
          <div className="hidden lg:flex items-center gap-4 text-xs text-content-muted shrink-0">
            <span><span className="text-status-orange font-medium">{totalProducts}</span> produits</span>
            <span><span className="text-status-success font-medium">{totalOrders30d}</span> cmd/30j</span>
            <span className="text-content-muted">{group.businesses.length} établ.</span>
          </div>
        </button>

        {/* Delete — ancré sur le header uniquement */}
        <button
          onClick={(e) => { e.stopPropagation(); onDeleteClick(group); }}
          title="Supprimer l'organisation"
          className="absolute right-3 top-1/2 -translate-y-1/2 p-1.5 rounded-lg text-content-muted hover:text-status-error hover:bg-badge-error transition-colors"
        >
          <Trash2 className="w-4 h-4" />
        </button>
      </div>

      {/* Businesses list */}
      {expanded && (
        <div className="border-t border-surface-border divide-y divide-surface-border/50">
          {group.businesses.map((biz) => {
            const typeLabels = biz.business_types.length > 0
              ? biz.business_types.join(', ')
              : '-';
            const isDuplicate = biz.public_slug ? duplicatedSlugs.has(biz.public_slug) : false;

            return (
              <div key={biz.business_id} className="flex items-center gap-3 px-4 py-3 bg-surface-input/20 hover:bg-surface-input/40 transition-colors">
                {/* Indent */}
                <div className="w-4 shrink-0" />

                {/* Business name + type */}
                <div className="flex-1 min-w-0">
                  <p className="text-sm font-medium text-content-primary truncate">{biz.business_name}</p>
                  <p className="text-xs text-content-muted truncate">{typeLabels}</p>
                </div>

                {/* Slug boutique */}
                <div className="hidden sm:block shrink-0">
                  <SlugBadge slug={biz.public_slug} isDuplicate={isDuplicate} />
                </div>

                {/* Features tags */}
                <div className="hidden md:flex flex-wrap gap-1 max-w-[200px]">
                  {biz.features.length > 0
                    ? biz.features.slice(0, 3).map((f) => (
                        <span key={f} className="text-xs px-1.5 py-0.5 rounded bg-badge-brand text-content-brand border border-brand-800">
                          {f}
                        </span>
                      ))
                    : <span className="text-xs text-content-muted italic">aucune feature</span>}
                  {biz.features.length > 3 && (
                    <span className="text-xs text-content-muted">+{biz.features.length - 3}</span>
                  )}
                </div>

                {/* Stats */}
                <div className="hidden lg:flex items-center gap-4 text-xs text-content-muted shrink-0">
                  <span><span className="text-status-orange">{biz.products_count}</span> prod.</span>
                  <span><span className="text-status-success">{biz.orders_30d}</span> cmd</span>
                  <span><span className="text-status-info">{biz.members_count}</span> mbr</span>
                </div>

                {/* Gear */}
                <button
                  onClick={() => onConfigClick(biz)}
                  title="Gérer type & modules"
                  className="p-1.5 rounded-lg text-content-muted hover:text-content-brand hover:bg-badge-brand transition-colors shrink-0"
                >
                  <Settings className="w-4 h-4" />
                </button>
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}
