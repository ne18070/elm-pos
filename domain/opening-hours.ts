/**
 * Horaires d'ouverture (businesses.opening_hours, migration 264).
 *
 * Même règle à trois endroits, à changer ensemble : `_shop_open_at` (SQL), ici,
 * `buyer_app/lib/models/opening_hours.dart`. Tout se compte en minutes depuis lundi
 * 00:00, à l'heure de la BOUTIQUE.
 */

/** « HH:MM ». `to` <= `from` : finit le lendemain ; heures égales = 24 h. */
export interface OpeningRange { from: string; to: string }
/** Jour ISO (1 lundi … 7 dimanche) → plages ; jour absent = fermé */
export type OpeningHours = Partial<Record<string, OpeningRange[]>>;

export const OPENING_DAYS = ['Lundi', 'Mardi', 'Mercredi', 'Jeudi', 'Vendredi', 'Samedi', 'Dimanche'] as const;
export const MAX_OPENING_RANGES = 3;

const DAY = 1440;
const WEEK = 7 * DAY;
const TIME = /^([01]\d|2[0-3]):[0-5]\d$/;

const toMinutes = (time: string) => Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5));
const toTime = (minutes: number) =>
  `${String(Math.floor((minutes % DAY) / 60)).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`;
const rangeLength = (r: OpeningRange) => {
  const length = toMinutes(r.to) - toMinutes(r.from);
  return length > 0 ? length : length + DAY;
};

/** « 19 h », « 11 h 30 » */
export function hourLabel(minutes: number): string {
  const m = minutes % 60;
  return `${Math.floor((minutes % DAY) / 60)} h${m === 0 ? '' : ` ${String(m).padStart(2, '0')}`}`;
}

/** null : non indiqués, ou illisibles (rien n'est alors affiché ni bloqué) */
export function parseOpeningHours(value: unknown): OpeningHours | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const hours: OpeningHours = {};
  for (let day = 1; day <= 7; day++) {
    const ranges = (value as Record<string, unknown>)[day];
    if (!Array.isArray(ranges)) continue;
    const valid = ranges
      .filter((r): r is OpeningRange => TIME.test(r?.from ?? '') && TIME.test(r?.to ?? ''))
      .map(({ from, to }) => ({ from, to }))
      .sort((a, b) => a.from.localeCompare(b.from));
    if (valid.length) hours[day] = valid;
  }
  return Object.keys(hours).length ? hours : null;
}

function weekRanges(hours: OpeningHours): { start: number; end: number }[] {
  return Object.entries(hours).flatMap(([day, ranges]) => (ranges ?? []).map((r) => {
    const start = (Number(day) - 1) * DAY + toMinutes(r.from);
    return { start, end: start + rangeLength(r) };
  }));
}

/** Minutes restantes avant la fin de la plage en cours ; null = fermé */
function minutesLeft(hours: OpeningHours, minute: number): number | null {
  const left = weekRanges(hours).flatMap(({ start, end }) =>
    [minute, minute + WEEK].filter((m) => m >= start && m < end).map((m) => end - m));
  return left.length ? Math.max(...left) : null;
}

/** Minute de la semaine à l'heure de la boutique ; fuseau illisible : celui de Dakar */
export function shopWeekMinute(timezone: string | null | undefined, at: Date = new Date()): number {
  const read = (timeZone: string) => {
    const parts = new Intl.DateTimeFormat('en-GB', {
      timeZone, weekday: 'short', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
    }).formatToParts(at);
    const get = (type: string) => parts.find((p) => p.type === type)?.value ?? '';
    const day = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(get('weekday'));
    return day * DAY + Number(get('hour')) * 60 + Number(get('minute'));
  };
  try {
    return read(timezone || 'Africa/Dakar');
  } catch {
    return read('Africa/Dakar');
  }
}

export function isOpenAt(hours: OpeningHours, minute: number): boolean {
  return minutesLeft(hours, minute) !== null;
}

/** « à 19 h » (aujourd'hui), « demain à 11 h 30 », « lundi à 11 h » */
export function nextOpeningLabel(hours: OpeningHours, minute: number): string {
  const next = Math.min(...weekRanges(hours).map(({ start }) => (start > minute ? start : start + WEEK)));
  const days = Math.floor(next / DAY) - Math.floor(minute / DAY);
  const day = days === 0 ? '' : days === 1 ? 'demain ' : `${OPENING_DAYS[Math.floor(next / DAY) % 7].toLowerCase()} `;
  return `${day}à ${hourLabel(next)}`;
}

/** « Ouvert · ferme à 23 h », « Fermé · ouvre demain à 11 h » */
export function openingStatusLabel(hours: OpeningHours, minute: number): string {
  if (!isOpenAt(hours, minute)) return `Fermé · ouvre ${nextOpeningLabel(hours, minute)}`;
  // Plages qui se suivent (jusqu'à minuit, puis dès minuit) : la vraie fermeture
  let left = 0;
  for (let more = minutesLeft(hours, minute); more !== null && left < WEEK; more = minutesLeft(hours, (minute + left) % WEEK)) {
    left += more;
  }
  if (left >= WEEK) return 'Ouvert 24 h/24';
  // Ferme dans plus de 24 h : l'heure seule serait comprise « aujourd'hui »
  return left > DAY ? 'Ouvert' : `Ouvert · ferme à ${hourLabel(minute + left)}`;
}

/** « 11 h – 15 h, 19 h – 2 h » ou « Fermé » */
export function dayHoursLabel(ranges: OpeningRange[] | undefined): string {
  if (!ranges?.length) return 'Fermé';
  return ranges
    .map((r) => (r.from === r.to ? '24 h/24' : `${hourLabel(toMinutes(r.from))} – ${hourLabel(toMinutes(r.to))}`))
    .join(', ');
}

/** Horaires proposés la première fois : la boutique n'a qu'à corriger */
export function suggestedOpeningHours(restaurant: boolean): OpeningHours {
  const range = restaurant ? { from: '11:00', to: '23:00' } : { from: '09:00', to: '19:00' };
  return Object.fromEntries(Array.from({ length: restaurant ? 7 : 6 }, (_, i) => [i + 1, [{ ...range }]]));
}

/**
 * Plage coupée en deux : la pause de l'après-midi d'un restaurant (15 h – 19 h), celle du
 * déjeuner (13 h – 15 h), sinon une heure au milieu. null : trop courte.
 */
export function splitOpeningRange(range: OpeningRange): [OpeningRange, OpeningRange] | null {
  if (!TIME.test(range.from) || !TIME.test(range.to)) return null;
  const from = toMinutes(range.from);
  const length = rangeLength(range);
  for (const [pause, resume] of [[15 * 60, 19 * 60], [13 * 60, 15 * 60]]) {
    if (from < pause && from + length > resume) {
      return [{ from: range.from, to: toTime(pause) }, { from: toTime(resume), to: range.to }];
    }
  }
  if (length < 180) return null;
  const middle = from + Math.floor((length - 60) / 120) * 60;
  return [{ from: range.from, to: toTime(middle) }, { from: toTime(middle + 60), to: range.to }];
}

/** Ce qui empêche d'enregistrer, dit à l'utilisateur ; null = rien */
export function openingHoursError(hours: OpeningHours): string | null {
  let open = false;
  for (let day = 1; day <= 7; day++) {
    const ranges = hours[day] ?? [];
    if (ranges.length) open = true;
    if (ranges.some((r) => !TIME.test(r.from) || !TIME.test(r.to))) {
      return `${OPENING_DAYS[day - 1]} : indiquez l’heure d’ouverture et l’heure de fermeture.`;
    }
    const sorted = [...ranges].sort((a, b) => a.from.localeCompare(b.from));
    if (sorted.some((r, i) => i > 0 && toMinutes(r.from) < toMinutes(sorted[i - 1].from) + rangeLength(sorted[i - 1]))) {
      return `${OPENING_DAYS[day - 1]} : les deux plages se chevauchent. Corrigez les heures.`;
    }
  }
  return open ? null : 'Indiquez au moins un jour d’ouverture, ou retirez vos horaires.';
}

/** Même règle que `_is_restaurant` (migration 264) */
export function isRestaurant(business: { type?: string | null; types?: string[] | null }): boolean {
  return business.type === 'restaurant' || !!business.types?.includes('restaurant');
}
