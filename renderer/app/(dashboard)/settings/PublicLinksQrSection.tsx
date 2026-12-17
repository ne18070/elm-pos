import { useState, useEffect } from 'react';
import Link from 'next/link';
import { Copy, ArrowRight, Download, Loader2, Smartphone, Printer } from 'lucide-react';
import { useAuthStore } from '@/store/auth';
import { useNotificationStore } from '@/store/notifications';
import { ALL_PUBLIC_MODULES, getAppUrl, qrImageUrl } from './settings-utils';
import { buildPublicBusinessRef } from '@services/supabase/public-business-ref';
import { toUserError } from '@/lib/user-error';
import { hasFeature } from '@/lib/permissions';
import { getDirectoryListed, setDirectoryListed } from '@services/supabase/business';

function loadImage(src: string): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onload  = () => resolve(img);
    img.onerror = () => reject(new Error(`Image introuvable : ${src}`));
    img.src = src;
  });
}

/**
 * Dessine le QR + le logo au centre directement sur un canvas, sans
 * html2canvas : ce dernier recopie et ré-analyse toute la page, et le moindre
 * style ou image qu'il ne gère pas faisait échouer l'export. Un logo
 * illisible n'empêche pas l'export (repli sur le logo ELM, puis sans logo).
 */
export async function renderQrPng(qrUrl: string, logoUrl: string | null): Promise<Blob> {
  const SIZE = 540;
  const PAD  = 24;
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = SIZE;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Canvas indisponible');

  ctx.fillStyle = '#ffffff';
  ctx.fillRect(0, 0, SIZE, SIZE);
  ctx.drawImage(await loadImage(qrUrl), PAD, PAD, SIZE - 2 * PAD, SIZE - 2 * PAD);

  const logo = await loadImage(logoUrl || '/logo.png')
    .catch(() => (logoUrl ? loadImage('/logo.png') : null))
    .catch(() => null);
  if (logo) {
    // Même proportions que l'aperçu : pastille 48 px dans un QR de 180 px
    // (ecc=H tolère largement cette surface masquée).
    const box   = Math.round(SIZE * 48 / 180);
    const x     = (SIZE - box) / 2;
    const inner = box * 0.75;
    ctx.fillStyle   = '#ffffff';
    ctx.strokeStyle = '#f1f5f9';
    ctx.lineWidth   = 3;
    ctx.beginPath();
    if (ctx.roundRect) ctx.roundRect(x, x, box, box, box * 0.2);
    else ctx.rect(x, x, box, box);
    ctx.fill();
    ctx.stroke();
    const scale = Math.min(inner / logo.naturalWidth, inner / logo.naturalHeight);
    const w = logo.naturalWidth * scale;
    const h = logo.naturalHeight * scale;
    ctx.drawImage(logo, (SIZE - w) / 2, (SIZE - h) / 2, w, h);
  }

  return new Promise((resolve, reject) => {
    canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('Export PNG impossible'))), 'image/png');
  });
}

export function PublicLinksQrSection() {
  const { business } = useAuthStore();
  const { success, error: notifError } = useNotificationStore();
  const [downloadingQr, setDownloadingQr] = useState<string | null>(null);

  if (!business) return null;

  async function downloadQrPng(moduleKey: string, moduleLabel: string, url: string) {
    if (!business) return;

    setDownloadingQr(moduleKey);
    try {
      const blob = await renderQrPng(qrImageUrl(url), business.logo_url ?? null);
      const href = URL.createObjectURL(blob);
      const link = document.createElement('a');
      link.href = href;
      link.download = `${business.public_slug || 'business'}-${moduleKey}-qr.png`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(href), 10_000);
      success(`QR Code ${moduleLabel} exporté`);
    } catch (err) {
      console.error('[QR export]', err);
      notifError(toUserError(err));
    } finally {
      setDownloadingQr(null);
    }
  }

  const publicModules = ALL_PUBLIC_MODULES.filter(({ features, bizTypes }) => {
    const hasF = features.some(f => hasFeature(business, f));
    const hasT = bizTypes?.some(t => hasFeature(business, t));
    return hasF || hasT;
  });

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
        <div>
          <h2 className="font-semibold text-content-primary">Liens publics & QR Codes</h2>
          <p className="text-xs text-content-muted mt-0.5">Partagez votre catalogue ou vos services avec vos clients</p>
        </div>
        <button
          onClick={() => {
            const allLinks = publicModules.map(({ key, label }) => {
              const publicRef = buildPublicBusinessRef(business.name, business.public_slug);
              return `${label}: ${getAppUrl()}/${key}/${publicRef}`;
            }).join('\n');
            navigator.clipboard.writeText(allLinks).then(() => success('Tous les liens copiés'));
          }}
          className="btn-secondary h-9 px-4 text-xs flex items-center gap-2"
        >
          <Copy className="w-3.5 h-3.5" /> Copier tous les liens
        </button>
      </div>

      <DirectoryListingToggle businessId={business.id} />

      <Link href="/affiche-app"
        className="flex items-center gap-4 p-4 rounded-2xl border border-surface-border bg-surface-card hover:bg-surface-hover transition-colors">
        <div className="w-11 h-11 rounded-xl bg-badge-brand flex items-center justify-center shrink-0">
          <Printer className="w-5 h-5 text-content-brand" />
        </div>
        <div className="min-w-0 flex-1">
          <p className="text-sm font-semibold text-content-primary">Affiche de l&apos;app mobile</p>
          <p className="text-xs text-content-secondary">QR Android et iPhone avec votre logo, à imprimer pour le comptoir</p>
        </div>
        <ArrowRight className="w-4 h-4 text-content-muted shrink-0" />
      </Link>

      {!business.public_slug && (
        <div className="p-4 bg-badge-error/20 border border-status-error/20 rounded-2xl flex items-start gap-3">
          <div className="text-status-error">⚠</div>
          <div>
            <p className="text-sm font-bold text-status-error leading-tight">Slug public non défini</p>
            <p className="text-xs text-content-secondary mt-1">
              Veuillez définir un slug dans les paramètres de l&apos;établissement pour générer des liens valides.
            </p>
          </div>
        </div>
      )}

      <div className="grid grid-cols-1 gap-6 xl:grid-cols-2">
        {publicModules.map(({ key, label, icon: Icon }) => {
          const publicRef = buildPublicBusinessRef(business.name, business.public_slug);
          const url = `${getAppUrl()}/${key}/${publicRef}`;

          return (
            <div key={key} className="rounded-2xl border border-surface-border bg-surface-card overflow-hidden shadow-sm hover:border-brand-500/30 transition-all group">
              <div className="p-4 space-y-4">
                <div className="flex items-center justify-between gap-3">
                  <div className="flex items-center gap-3 min-w-0">
                    <div className="w-10 h-10 rounded-xl bg-brand-500/10 border border-brand-500/20 flex items-center justify-center shrink-0">
                      <Icon className="w-5 h-5 text-content-brand" />
                    </div>
                    <div className="min-w-0">
                      <p className="font-bold text-content-primary">{label}</p>
                      <p className="text-[10px] font-mono text-content-secondary truncate">{url}</p>
                    </div>
                  </div>
                  <button
                    type="button"
                    onClick={() => downloadQrPng(key, label, url)}
                    disabled={downloadingQr === key || !business.public_slug}
                    className="p-2.5 bg-surface-input hover:bg-surface-hover text-content-secondary hover:text-content-primary rounded-xl border border-surface-border transition-all shrink-0"
                    title="Exporter en PNG"
                  >
                    {downloadingQr === key ? <Loader2 className="w-4 h-4 animate-spin" /> : <Download className="w-4 h-4" />}
                  </button>
                </div>

                <div className="flex items-center gap-2">
                  <button
                    type="button"
                    onClick={() => navigator.clipboard.writeText(url).then(() => success('Lien copié'))}
                    disabled={!business.public_slug}
                    className="flex-1 btn-secondary h-9 text-xs flex items-center justify-center gap-2"
                  >
                    <Copy className="w-3.5 h-3.5" /> Copier
                  </button>
                  <a
                    href={url}
                    target="_blank"
                    rel="noreferrer"
                    className={`flex-1 btn-secondary h-9 text-xs flex items-center justify-center gap-2 ${!business.public_slug ? 'pointer-events-none opacity-50' : ''}`}
                  >
                    <ArrowRight className="w-3.5 h-3.5" /> Ouvrir
                  </a>
                </div>

                {/* QR Visual */}
                <div className="rounded-2xl bg-white p-5 border border-surface-border flex items-center justify-center relative group-hover:scale-[1.02] transition-transform">
                  {!business.public_slug && (
                    <div className="absolute inset-0 z-10 bg-white/80 backdrop-blur-[1px] flex items-center justify-center p-6 text-center">
                      <p className="text-xs text-content-muted font-medium italic">Enregistrez un slug public pour générer le QR</p>
                    </div>
                  )}
                  <div
                    id={`public-qr-${key}`}
                    className="relative w-[180px] h-[180px] rounded-[24px] bg-white p-2"
                  >
                    <img
                      src={qrImageUrl(url)}
                      alt={`QR ${label}`}
                      crossOrigin="anonymous"
                      className="w-full h-full object-contain"
                    />
                    <div className="absolute inset-0 flex items-center justify-center pointer-events-none">
                      <div
                        className="w-12 h-12 rounded-xl border border-slate-100 shadow-sm overflow-hidden flex items-center justify-center p-1.5"
                        style={{ backgroundColor: '#ffffff' }}
                      >
                        {business.logo_url ? (
                          <img
                            src={business.logo_url}
                            alt="logo"
                            crossOrigin="anonymous"
                            className="max-w-full max-h-full object-contain"
                          />
                        ) : (
                          <img
                            src="/logo.png"
                            alt="ELM"
                            className="max-w-full max-h-full object-contain"
                          />
                        )}
                      </div>
                    </div>
                  </div>
                </div>
              </div>
            </div>
          );
        })}
      </div>
      
      {publicModules.length === 0 && (
        <div className="card p-12 text-center text-content-muted italic bg-surface/30">
          Aucun module public disponible pour votre type d&apos;activité.
        </div>
      )}
    </div>
  );
}

/** Présence dans l'annuaire de l'app mobile « ELM Boutique » (list_directory_businesses). */
function DirectoryListingToggle({ businessId }: { businessId: string }) {
  const { success, error: notifError } = useNotificationStore();
  const [listed, setListed] = useState<boolean | null>(null);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let cancelled = false;
    getDirectoryListed(businessId)
      .then((value) => { if (!cancelled) setListed(value); })
      .catch(() => { if (!cancelled) setListed(true); });
    return () => { cancelled = true; };
  }, [businessId]);

  async function toggle() {
    if (listed === null || saving) return;
    const next = !listed;
    setListed(next);
    setSaving(true);
    try {
      await setDirectoryListed(businessId, next);
      success(next ? "Votre établissement apparaît dans l'app ELM Boutique" : "Votre établissement est retiré de l'app ELM Boutique");
    } catch (err) {
      setListed(!next);
      notifError(toUserError(err));
    } finally {
      setSaving(false);
    }
  }

  return (
    <button
      type="button"
      role="switch"
      aria-checked={listed ?? false}
      onClick={toggle}
      disabled={listed === null || saving}
      className="w-full flex items-center justify-between gap-4 p-4 bg-surface-card border border-surface-border rounded-2xl hover:bg-surface-hover transition-colors text-left disabled:opacity-60"
    >
      <span className="flex items-center gap-3 min-w-0">
        <span className="w-10 h-10 rounded-xl bg-brand-500/10 border border-brand-500/20 flex items-center justify-center shrink-0">
          <Smartphone className="w-5 h-5 text-content-brand" />
        </span>
        <span className="min-w-0">
          <span className="block text-sm font-bold text-content-primary">Visible dans l&apos;app ELM Boutique</span>
          <span className="block text-xs text-content-muted mt-0.5">
            {listed === false
              ? 'Masqué — seuls vos liens partagés donnent accès à votre catalogue'
              : "Les clients peuvent trouver votre boutique ou vos services dans la recherche de l'app"}
          </span>
        </span>
      </span>
      <span
        aria-hidden
        className={`relative w-11 h-6 rounded-full shrink-0 transition-colors ${listed ? 'bg-brand-600' : 'bg-surface-input border border-surface-border'}`}
      >
        <span className={`absolute top-0.5 w-5 h-5 rounded-full bg-white shadow transition-all ${listed ? 'left-[22px]' : 'left-0.5'}`} />
      </span>
    </button>
  );
}
