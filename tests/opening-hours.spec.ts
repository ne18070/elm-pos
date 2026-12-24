import { test, expect } from '@playwright/test';
import {
  dayHoursLabel, isOpenAt, isRestaurant, openingHoursError, openingStatusLabel, parseOpeningHours, shopWeekMinute,
  splitOpeningRange, suggestedOpeningHours,
} from '../domain/opening-hours';

// Mêmes cas que buyer_app/test/opening_hours_test.dart : la règle est partagée
const hours = parseOpeningHours({
  1: [{ from: '11:00', to: '15:00' }, { from: '19:00', to: '02:00' }],
  7: [{ from: '19:30', to: '01:00' }],
})!;
/** Jour ISO, heure, minute → minute de la semaine */
const at = (day: number, h: number, m = 0) => (day - 1) * 1440 + h * 60 + m;

test.describe('horaires d’ouverture', () => {
  test('ouvert ou fermé, plage qui finit le lendemain, dimanche soir', () => {
    expect(isOpenAt(hours, at(1, 11))).toBe(true);
    expect(isOpenAt(hours, at(1, 15))).toBe(false);
    expect(isOpenAt(hours, at(2, 1, 59))).toBe(true);
    expect(isOpenAt(hours, at(2, 2))).toBe(false);
    expect(isOpenAt(hours, at(1, 0, 30))).toBe(true);
    expect(isOpenAt(hours, at(1, 1))).toBe(false);
  });

  test('état affiché', () => {
    expect(openingStatusLabel(hours, at(1, 0, 30))).toBe('Ouvert · ferme à 1 h');
    expect(openingStatusLabel(hours, at(1, 16))).toBe('Fermé · ouvre à 19 h');
    expect(openingStatusLabel(hours, at(6, 3))).toBe('Fermé · ouvre demain à 19 h 30');
    expect(openingStatusLabel(hours, at(2, 3))).toBe('Fermé · ouvre dimanche à 19 h 30');
    const always = Object.fromEntries([1, 2, 3, 4, 5, 6, 7].map((d) => [d, [{ from: '00:00', to: '00:00' }]]));
    expect(openingStatusLabel(always, at(3, 12))).toBe('Ouvert 24 h/24');
    const joined = { 1: [{ from: '18:00', to: '00:00' }], 2: [{ from: '00:00', to: '03:00' }] };
    expect(openingStatusLabel(joined, at(1, 20))).toBe('Ouvert · ferme à 3 h');
    expect(dayHoursLabel(hours[1])).toBe('11 h – 15 h, 19 h – 2 h');
    expect(dayHoursLabel(hours[2])).toBe('Fermé');
  });

  test('heure de la boutique, pas celle du navigateur', () => {
    const monday = new Date('2026-12-21T23:30:00Z');
    expect(shopWeekMinute('Africa/Dakar', monday)).toBe(at(1, 23, 30));
    expect(shopWeekMinute('Europe/Paris', monday)).toBe(at(2, 0, 30));
    expect(shopWeekMinute('Pas/UnFuseau', monday)).toBe(at(1, 23, 30));
  });

  test('illisible ou vide : non indiqués', () => {
    expect(parseOpeningHours(null)).toBeNull();
    expect(parseOpeningHours({})).toBeNull();
    expect(parseOpeningHours({ 1: [{ from: '25:00', to: '9' }] })).toBeNull();
  });

  test('saisie : coupure, chevauchement, heure vide, aucun jour', () => {
    expect(splitOpeningRange({ from: '11:00', to: '23:00' }))
      .toEqual([{ from: '11:00', to: '15:00' }, { from: '19:00', to: '23:00' }]);
    expect(splitOpeningRange({ from: '09:00', to: '19:00' }))
      .toEqual([{ from: '09:00', to: '13:00' }, { from: '15:00', to: '19:00' }]);
    expect(splitOpeningRange({ from: '09:00', to: '11:00' })).toBeNull();
    expect(openingHoursError(hours)).toBeNull();
    expect(openingHoursError(suggestedOpeningHours(true))).toBeNull();
    expect(openingHoursError({ 2: [{ from: '09:00', to: '19:00' }, { from: '18:00', to: '23:00' }] })).toContain('Mardi');
    expect(openingHoursError({ 3: [{ from: '', to: '19:00' }] })).toContain('Mercredi');
    expect(openingHoursError({})).toContain('au moins un jour');
  });

  test('restaurant : type ou activité', () => {
    expect(isRestaurant({ type: 'restaurant' })).toBe(true);
    expect(isRestaurant({ type: 'retail', types: ['retail', 'restaurant'] })).toBe(true);
    expect(isRestaurant({ type: 'retail', types: null })).toBe(false);
  });
});
