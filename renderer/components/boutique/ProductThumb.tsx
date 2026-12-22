'use client';

import { useState } from 'react';
import { productThumbUrl } from '@/lib/product-thumb';

/** Photos sans miniature (anciennes, pas encore rattrapées) : pas de 2e essai sur la page. */
const missingThumbs = new Set<string>();

interface ProductThumbProps {
  src: string;
  alt: string;
  className?: string;
}

/**
 * Photo d'un produit dans une liste ou une grille (affichée bien en dessous de
 * 640 px) : charge la miniature, et la photo entière quand elle manque. La fiche
 * produit et le zoom gardent la photo entière.
 */
export function ProductThumb({ src, alt, className }: ProductThumbProps) {
  const thumb = productThumbUrl(src);
  const [failed, setFailed] = useState(() => !thumb || missingThumbs.has(src));

  return (
    <img
      src={failed || !thumb ? src : thumb}
      alt={alt}
      loading="lazy"
      decoding="async"
      className={className}
      onError={failed ? undefined : () => {
        missingThumbs.add(src);
        setFailed(true);
      }}
    />
  );
}
