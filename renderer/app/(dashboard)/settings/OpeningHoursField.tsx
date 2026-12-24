import { Plus, X } from 'lucide-react';
import {
  MAX_OPENING_RANGES, OPENING_DAYS, dayHoursLabel, splitOpeningRange, suggestedOpeningHours,
  type OpeningHours, type OpeningRange,
} from '@domain/opening-hours';

interface OpeningHoursFieldProps {
  /** null : horaires non indiqués */
  value: OpeningHours | null;
  restaurant: boolean;
  onChange: (value: OpeningHours | null) => void;
}

/** Horaires d'ouverture (migration 264) — même saisie que « Ma boutique › Horaires » de l'app */
export function OpeningHoursField({ value, restaurant, onChange }: OpeningHoursFieldProps) {
  const setDay = (day: number, ranges: OpeningRange[]) => {
    const next = { ...value };
    if (ranges.length) next[day] = ranges;
    else delete next[day];
    onChange(next);
  };
  const openDays = Object.keys(value ?? {});
  const linkButton = 'min-h-[44px] inline-flex items-center gap-1.5 text-sm font-medium text-content-brand hover:underline';

  return (
    <fieldset className="min-w-0">
      <legend className="label">Horaires d&apos;ouverture</legend>
      <p className="text-xs text-content-muted">
        {restaurant
          ? 'Vos clients voient si vous êtes ouvert. En dehors de ces horaires, ils ne peuvent pas commander en ligne.'
          : 'Vos clients voient si vous êtes ouvert. En dehors de ces horaires, ils peuvent toujours commander : la page leur dit que vous vous en occupez à l’ouverture.'}
      </p>
      {!value ? (
        <button type="button" onClick={() => onChange(suggestedOpeningHours(restaurant))} className={linkButton}>
          <Plus className="w-4 h-4" /> Indiquer mes horaires
        </button>
      ) : (
        <>
          <ul className="mt-2 divide-y divide-surface-border">
            {OPENING_DAYS.map((name, i) => {
              const day = i + 1;
              const ranges = value[day] ?? [];
              const change = (index: number, patch: Partial<OpeningRange>) =>
                setDay(day, ranges.map((r, j) => (j === index ? { ...r, ...patch } : r)));
              const parts = ranges.length > 0 && ranges.length < MAX_OPENING_RANGES
                ? splitOpeningRange(ranges[ranges.length - 1]) : null;
              return (
                <li key={name} className="py-2 sm:flex sm:items-start sm:gap-4">
                  <label className="flex min-h-[44px] w-36 shrink-0 items-center gap-2 text-sm font-medium text-content-primary">
                    <input
                      type="checkbox"
                      className="h-5 w-5 accent-brand-600"
                      checked={ranges.length > 0}
                      onChange={(e) => setDay(day, e.target.checked
                        ? (value[openDays[0]] ?? suggestedOpeningHours(restaurant)[1]!).map((r) => ({ ...r }))
                        : [])}
                    />
                    {name}
                  </label>
                  <div className="min-w-0 flex-1">
                    {ranges.length === 0 && (
                      <p className="flex min-h-[44px] items-center text-sm text-content-muted">{dayHoursLabel([])}</p>
                    )}
                    {ranges.map((range, index) => (
                      <div key={index} className="flex min-h-[44px] flex-wrap items-center gap-2 text-sm text-content-secondary">
                        <input
                          type="time" value={range.from} aria-label={`${name}, ouverture`}
                          onChange={(e) => change(index, { from: e.target.value })} className="input w-32"
                        />
                        à
                        <input
                          type="time" value={range.to} aria-label={`${name}, fermeture`}
                          onChange={(e) => change(index, { to: e.target.value })} className="input w-32"
                        />
                        {range.from && range.to && range.to <= range.from && (
                          <span className="text-xs text-content-muted">{range.to === range.from ? '24 h/24' : 'le lendemain'}</span>
                        )}
                        {ranges.length > 1 && (
                          <button
                            type="button" aria-label={`Retirer cette plage du ${name.toLowerCase()}`}
                            onClick={() => setDay(day, ranges.filter((_, j) => j !== index))}
                            className="flex h-11 w-11 items-center justify-center rounded-lg text-content-muted hover:bg-badge-error hover:text-status-error"
                          >
                            <X className="w-4 h-4" />
                          </button>
                        )}
                      </div>
                    ))}
                    {ranges.length > 0 && (
                      <div className="flex flex-wrap gap-x-5">
                        {parts && (
                          <button type="button" className={linkButton} onClick={() => setDay(day, [...ranges.slice(0, -1), ...parts])}>
                            Ajouter une coupure
                          </button>
                        )}
                        {openDays.length > 1 && (
                          <button
                            type="button" className={linkButton}
                            onClick={() => onChange(Object.fromEntries(openDays.map((d) => [d, ranges.map((r) => ({ ...r }))])))}
                          >
                            Copier sur les autres jours ouverts
                          </button>
                        )}
                      </div>
                    )}
                  </div>
                </li>
              );
            })}
          </ul>
          <button type="button" onClick={() => onChange(null)} className="min-h-[44px] text-sm font-medium text-status-error hover:underline">
            Ne plus afficher d&apos;horaires
          </button>
        </>
      )}
    </fieldset>
  );
}
