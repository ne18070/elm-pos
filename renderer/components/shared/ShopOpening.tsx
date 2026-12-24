'use client';

import { useEffect, useMemo, useState } from 'react';
import { ChevronDown, Clock } from 'lucide-react';
import {
  OPENING_DAYS, dayHoursLabel, isOpenAt, nextOpeningLabel, openingStatusLabel, parseOpeningHours, shopWeekMinute,
  type OpeningHours,
} from '@domain/opening-hours';
import { cn } from '@/lib/utils';

export interface ShopOpeningState {
  hours: OpeningHours;
  open: boolean;
  /** « Ouvert · ferme à 23 h » */
  status: string;
  /** « demain à 11 h » */
  next: string;
  /** 1 lundi … 7 dimanche, à l'heure de la boutique */
  today: number;
}

/** État à l'heure de la boutique, relu chaque minute ; null = horaires non indiqués (migration 264) */
export function useShopOpening(
  info: { opening_hours?: unknown; timezone?: string | null } | null | undefined,
): ShopOpeningState | null {
  const [, tick] = useState(0);
  const hours = useMemo(() => parseOpeningHours(info?.opening_hours), [info?.opening_hours]);
  useEffect(() => {
    if (!hours) return;
    const timer = setInterval(() => tick((n) => n + 1), 60_000);
    return () => clearInterval(timer);
  }, [hours]);
  if (!hours) return null;
  const minute = shopWeekMinute(info?.timezone);
  return {
    hours,
    open: isOpenAt(hours, minute),
    status: openingStatusLabel(hours, minute),
    next: nextOpeningLabel(hours, minute),
    today: Math.floor(minute / 1440) + 1,
  };
}

/** « Ouvert · ferme à 23 h », les horaires de la semaine au toucher */
export function ShopOpeningHours({ opening, className }: { opening: ShopOpeningState; className?: string }) {
  return (
    <details className={cn('group rounded-xl border border-surface-border bg-surface-card', className)}>
      <summary className="flex min-h-[44px] cursor-pointer list-none items-center gap-2 px-4 py-2 text-sm font-semibold [&::-webkit-details-marker]:hidden">
        <Clock className="w-4 h-4 shrink-0 text-content-muted" />
        <span className={cn('flex-1', opening.open ? 'text-status-success' : 'text-status-error')}>{opening.status}</span>
        <ChevronDown className="w-4 h-4 shrink-0 text-content-muted transition-transform group-open:rotate-180" />
      </summary>
      <dl className="space-y-1.5 px-4 pb-4 pt-1 text-sm">
        {OPENING_DAYS.map((name, i) => (
          <div
            key={name}
            className={cn('flex justify-between gap-4', i + 1 === opening.today ? 'font-semibold text-content-primary' : 'text-content-secondary')}
          >
            <dt>{name}</dt>
            <dd className="text-right">{dayHoursLabel(opening.hours[i + 1])}</dd>
          </div>
        ))}
      </dl>
    </details>
  );
}
