/** Logo Google Play (triangle), monochrome : hérite de la couleur du texte (currentColor). */
export function GooglePlayIcon({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 24 24" className={className} fill="currentColor" aria-hidden="true">
      <path d="M3.6 1.8c-.3.3-.5.8-.5 1.4v17.6c0 .6.2 1.1.5 1.4l.1.1 9.9-9.9v-.2L3.7 1.7l-.1.1Z" />
      <path d="m16.9 15.7-3.3-3.3v-.2l3.3-3.3.1.1 3.9 2.2c1.1.6 1.1 1.7 0 2.3l-3.9 2.2h-.1Z" />
      <path d="M17 15.6 13.6 12 3.6 22.2c.4.4 1 .4 1.7.1L17 15.6" />
      <path d="M17 8.4 5.3 1.7c-.7-.4-1.3-.3-1.7.1L13.6 12 17 8.4Z" />
    </svg>
  );
}
