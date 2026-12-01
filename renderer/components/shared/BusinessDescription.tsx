'use client';

import { useLayoutEffect, useRef, useState } from 'react';
import { cn } from '@/lib/utils';

interface BusinessDescriptionProps {
  /** businesses.description (migration 181), saisie dans l'app ELM Boutique */
  text?: string | null;
  /** `onDark` : sur un bandeau sombre (hero de /services) */
  tone?: 'default' | 'onDark';
  className?: string;
}

/**
 * Présentation de l'établissement sur ses pages publiques, repliée sur 3 lignes
 * avec « Voir plus » quand elle est plus longue.
 */
export function BusinessDescription({ text, tone = 'default', className }: BusinessDescriptionProps) {
  const value = (text ?? '').trim();
  const ref = useRef<HTMLParagraphElement>(null);
  const [expanded, setExpanded] = useState(false);
  const [overflows, setOverflows] = useState(false);

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el || expanded) return;
    const measure = () => setOverflows(el.scrollHeight > el.clientHeight + 1);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, [value, expanded]);

  if (!value) return null;

  const onDark = tone === 'onDark';
  return (
    <div className={className}>
      <p
        ref={ref}
        className={cn(
          'text-sm leading-relaxed whitespace-pre-line break-words',
          onDark ? 'text-white/80' : 'text-content-secondary',
          !expanded && 'line-clamp-3',
        )}
      >
        {value}
      </p>
      {(overflows || expanded) && (
        <button
          type="button"
          onClick={() => setExpanded((v) => !v)}
          className={cn(
            'mt-1 min-h-[44px] sm:min-h-0 text-sm font-semibold',
            onDark ? 'text-sky-300 hover:text-white' : 'text-brand-500 hover:text-brand-600',
          )}
        >
          {expanded ? 'Voir moins' : 'Voir plus'}
        </button>
      )}
    </div>
  );
}
