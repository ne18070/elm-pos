import { cn, displayCurrency } from '@/lib/utils';
import type { Plan } from '@services/supabase/subscriptions';

export interface PlanPeriod {
  planId: string;
  days: string;
  mode: 'jours' | 'mois';
}

/** Durée saisie, en jours (un mois = 30 jours). */
export function periodDays({ days, mode }: Pick<PlanPeriod, 'days' | 'mode'>): number {
  return mode === 'mois' ? (parseInt(days) || 1) * 30 : parseInt(days) || 30;
}

export const FIELD_LABEL = 'label text-[10px] font-black uppercase tracking-widest text-content-muted';

/** Plan + durée d'une activation (abonnement ou demande approuvée). */
export function PlanPeriodFields({ value, plans, onChange }: {
  value: PlanPeriod | null;
  plans: Plan[];
  onChange: (patch: Partial<PlanPeriod>) => void;
}) {
  return (
    <>
      <label className="block">
        <span className={FIELD_LABEL}>Plan</span>
        <select value={value?.planId ?? ''} onChange={(e) => onChange({ planId: e.target.value })} className="input h-12">
          {plans.map((p) => (
            <option key={p.id} value={p.id}>{p.label} ({p.price.toLocaleString('fr-FR')} {displayCurrency(p.currency)})</option>
          ))}
        </select>
      </label>
      <div className="grid grid-cols-2 gap-4">
        <label className="block">
          <span className={FIELD_LABEL}>Durée</span>
          <input type="number" min={1} value={value?.days ?? ''} onChange={(e) => onChange({ days: e.target.value })} className="input h-12" />
        </label>
        <div>
          <span className={FIELD_LABEL}>Unité</span>
          <div className="flex bg-surface-input rounded-xl p-1 h-12">
            {(['jours', 'mois'] as const).map((m) => (
              <button key={m} type="button" aria-pressed={value?.mode === m} onClick={() => onChange({ mode: m })}
                className={cn('flex-1 rounded-lg text-[10px] font-black uppercase tracking-widest transition-all',
                  value?.mode === m ? 'bg-brand-600 text-white shadow-lg' : 'text-content-muted hover:text-content-primary')}>
                {m}
              </button>
            ))}
          </div>
        </div>
      </div>
    </>
  );
}
