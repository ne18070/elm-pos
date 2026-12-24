import { test, expect } from '@playwright/test';
import { awaitsAnswer, computeRoomTotal, isRequestExpired, nightsBetween } from '../domain/hotel-stay';

// 2026-12-24 = jeudi
test('nuits de vendredi et samedi au tarif week-end', () => {
  expect(computeRoomTotal('2026-12-24', '2026-12-28', 20000, 30000))
    .toEqual({ total: 100000, nights: 4, weekendNights: 2, hasWeekendRates: true });
});

test('sans tarif week-end (vide ou 0), toutes les nuits au tarif normal', () => {
  for (const weekend of [null, undefined, 0]) {
    const r = computeRoomTotal('2026-12-24', '2026-12-28', 20000, weekend);
    expect(r.total).toBe(80000);
    expect(r.hasWeekendRates).toBe(false);
  }
});

test('la nuit de dimanche est au tarif normal, le jour de départ ne compte pas', () => {
  expect(computeRoomTotal('2026-12-27', '2026-12-28', 20000, 30000).total).toBe(20000);
  expect(computeRoomTotal('2026-12-24', '2026-12-25', 20000, 30000).total).toBe(20000);
  expect(nightsBetween('2026-12-31', '2027-01-02')).toBe(2);
});

test('demande à traiter jusqu’au jour d’arrivée inclus, puis sans réponse', () => {
  const res = { status: 'requested', check_in: '2026-12-24' };
  expect(awaitsAnswer(res, '2026-12-24')).toBe(true);
  expect(isRequestExpired(res, '2026-12-24')).toBe(false);
  expect(awaitsAnswer(res, '2026-12-25')).toBe(false);
  expect(isRequestExpired(res, '2026-12-25')).toBe(true);
  expect(isRequestExpired({ ...res, status: 'confirmed' }, '2026-12-25')).toBe(false);
});
