/**
 * Règles d'un séjour à l'hôtel, partagées par le dashboard et la page publique.
 * Mêmes règles dans la base (migration 270) : _hotel_room_total, respond_hotel_reservation.
 */

export function nightsBetween(from: string, to: string): number {
  return Math.max(1, Math.round((new Date(to).getTime() - new Date(from).getTime()) / 86_400_000));
}

/**
 * Total hébergement : les nuits de vendredi (5) et samedi (6) au tarif week-end s'il est
 * défini (vide ou 0 = tarif normal).
 */
export function computeRoomTotal(
  checkIn: string,
  checkOut: string,
  basePrice: number,
  weekendPrice?: number | null,
): { total: number; nights: number; weekendNights: number; hasWeekendRates: boolean } {
  const end = new Date(checkOut + 'T12:00:00');
  const cur = new Date(checkIn + 'T12:00:00');
  let total = 0;
  let nights = 0;
  let weekendNights = 0;
  while (cur < end) {
    const day = cur.getDay();
    if ((day === 5 || day === 6) && weekendPrice) {
      total += Number(weekendPrice);
      weekendNights++;
    } else {
      total += Number(basePrice);
    }
    cur.setDate(cur.getDate() + 1);
    nights++;
  }
  return { total, nights: Math.max(1, nights), weekendNights, hasWeekendRates: weekendNights > 0 };
}

/** Demande en ligne restée sans réponse jusqu'après le jour d'arrivée (le jour même compte encore) */
export function isRequestExpired(res: { status: string; check_in: string }, today: string): boolean {
  return res.status === 'requested' && res.check_in < today;
}

/** Demande à laquelle l'hôtel doit répondre */
export function awaitsAnswer(res: { status: string; check_in: string }, today: string): boolean {
  return res.status === 'requested' && res.check_in >= today;
}
