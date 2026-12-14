export interface CurrentPosition {
  latitude: number;
  longitude: number;
  /** Précision annoncée par l'appareil, en mètres */
  accuracy: number;
}

/** Position actuelle de l'appareil, ou null (refusée, introuvable) : ne lève jamais */
export function readCurrentPosition(): Promise<CurrentPosition | null> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) { resolve(null); return; }
    navigator.geolocation.getCurrentPosition(
      ({ coords }) => resolve({ latitude: coords.latitude, longitude: coords.longitude, accuracy: coords.accuracy }),
      () => resolve(null),
      { enableHighAccuracy: true, timeout: 20_000, maximumAge: 30_000 },
    );
  });
}
