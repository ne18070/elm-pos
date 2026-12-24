'use client';

import { useState, useEffect } from 'react';
import { useParams } from 'next/navigation';
import { 
  Loader2, Upload, CheckCircle2, AlertCircle, FileText, 
  ShieldCheck, Smartphone, Send, HardDrive 
} from 'lucide-react';
import { getUploadBusiness, sendDossierFile, type UploadBusiness } from '@services/supabase/dossiers-public';
import { cn } from '@/lib/utils';

export default function PublicUploadView() {
  const { token } = useParams<{ token: string }>();
  const [business, setBusiness] = useState<UploadBusiness | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [uploading, setUploading] = useState(false);
  const [progress, setProgress] = useState(0);
  const [sentCount, setSentCount] = useState(0);
  /** Fichiers refusés ou non partis, avec la raison */
  const [failures, setFailures] = useState<{ name: string; reason: string }[]>([]);

  useEffect(() => {
    if (!token) return;
    getUploadBusiness(token)
      .then(setBusiness)
      .catch((e: Error) => setLoadError(e.message))
      .finally(() => setLoading(false));
  }, [token]);

  async function handleUpload(list: FileList | null) {
    const files = Array.from(list ?? []);
    if (files.length === 0) return;

    setUploading(true);
    setFailures([]);
    const failed: { name: string; reason: string }[] = [];
    let sent = 0;
    for (const [i, file] of files.entries()) {
      setProgress(Math.round((i / files.length) * 100));
      try {
        await sendDossierFile(token, file);
        sent++;
      } catch (e) {
        failed.push({ name: file.name, reason: e instanceof Error ? e.message : 'Envoi impossible.' });
      }
    }
    setSentCount((n) => n + sent);
    setFailures(failed);
    setUploading(false);
    setProgress(0);
  }

  if (loading) {
    return (
      <div className="min-h-screen bg-surface flex flex-col items-center justify-center p-6 text-center">
        <Loader2 className="w-10 h-10 animate-spin text-brand-500 mb-4" />
        <p className="text-content-secondary font-medium">Validation du lien sécurisé...</p>
      </div>
    );
  }

  if (!business) {
    return (
      <div className="min-h-screen bg-surface flex flex-col items-center justify-center p-6 text-center">
        <div className="w-20 h-20 bg-badge-error border border-status-error/20 rounded-full flex items-center justify-center mb-6">
          <AlertCircle className="w-10 h-10 text-status-error" />
        </div>
        <h1 className="text-2xl font-black text-content-primary mb-2">{loadError ? 'Page indisponible' : 'Lien invalide'}</h1>
        <p className="text-content-secondary max-w-sm mx-auto mb-8">{loadError ?? 'Ce lien de dépôt de documents a expiré ou n\'existe pas. Merci de contacter votre cabinet.'}</p>
        <button onClick={() => window.location.reload()} className="btn-secondary">Réessayer</button>
      </div>
    );
  }

  if (sentCount > 0 && failures.length === 0 && !uploading) {
    return (
      <div className="min-h-screen bg-surface flex flex-col items-center justify-center p-6 text-center animate-in fade-in zoom-in duration-500">
        <div className="w-24 h-24 bg-badge-success border border-status-success rounded-full flex items-center justify-center mb-8 shadow-xl shadow-status-success/20">
          <CheckCircle2 className="w-12 h-12 text-status-success" />
        </div>
        <h1 className="text-3xl font-black text-content-primary mb-3">{sentCount > 1 ? `${sentCount} documents envoyés !` : 'Document envoyé !'}</h1>
        <p className="text-content-secondary text-lg mb-8 max-w-md">Vos fichiers ont été déposés en toute sécurité dans votre dossier chez <strong>{business.name}</strong>.</p>
        <button onClick={() => setSentCount(0)} className="btn-secondary min-h-11">Envoyer d&apos;autres documents</button>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-surface flex flex-col items-center py-12 px-6">
      <div className="max-w-xl w-full space-y-10">
        
        {/* Header / Branding */}
        <div className="text-center">
          <div className="w-20 h-20 bg-white rounded-3xl shadow-2xl border border-surface-border flex items-center justify-center mx-auto mb-6 p-4">
             {business.logo_url ? (
               <img src={business.logo_url} alt="Logo" className="w-full h-full object-contain" />
             ) : (
               <HardDrive className="w-10 h-10 text-brand-500" />
             )}
          </div>
          <h1 className="text-2xl font-black text-content-primary tracking-tight">{business.name}</h1>
          <div className="inline-flex items-center gap-2 mt-4 px-4 py-1.5 rounded-full bg-badge-info/30 border border-status-info/20 text-status-info text-[10px] font-black uppercase tracking-widest">
             <ShieldCheck size={14} /> Espace de dépôt sécurisé
          </div>
        </div>

        {/* Upload Zone */}
        <div className="card p-8 border-2 border-surface-border bg-white space-y-6">
          <div className="text-center">
            <h2 className="text-lg font-bold text-content-primary">Déposer vos pièces</h2>
            <p className="text-sm text-content-secondary mt-1">Sélectionnez vos documents (photos, PDF, justificatifs) pour les ajouter à votre dossier.</p>
          </div>

          {failures.length > 0 && (
            <div role="alert" className="rounded-2xl border border-status-error/30 bg-badge-error p-4 text-sm text-status-error space-y-2">
              <p className="font-bold">
                {sentCount > 0 ? `${sentCount} envoyé${sentCount > 1 ? 's' : ''}, ` : ''}
                {failures.length} fichier{failures.length > 1 ? 's' : ''} non envoyé{failures.length > 1 ? 's' : ''}
              </p>
              <ul className="space-y-1">
                {failures.map((f, i) => (
                  <li key={i} className="break-words"><span className="font-semibold">{f.name}</span> : {f.reason}</li>
                ))}
              </ul>
            </div>
          )}

          <label className={cn(
            "flex flex-col items-center justify-center py-12 px-6 rounded-3xl border-2 border-dashed transition-all cursor-pointer group",
            uploading ? "opacity-50 cursor-wait border-surface-border bg-surface-input" : "border-brand-500/30 bg-brand-500/5 hover:border-brand-500 hover:bg-white hover:shadow-2xl"
          )}>
            {uploading ? (
              <div className="flex flex-col items-center">
                <Loader2 className="w-12 h-12 animate-spin text-brand-500 mb-4" />
                <p className="text-sm font-black text-content-primary">{progress}%</p>
                <p className="text-[10px] text-content-muted uppercase font-bold mt-1">Envoi en cours...</p>
              </div>
            ) : (
              <>
                <div className="w-16 h-16 bg-white rounded-2xl shadow-lg border border-surface-border flex items-center justify-center mb-4 group-hover:scale-110 transition-transform">
                  <Upload className="w-8 h-8 text-brand-500" />
                </div>
                <span className="text-sm font-black text-content-primary group-hover:text-brand-600">Appuyez pour choisir des fichiers</span>
                <span className="text-[10px] text-content-muted font-bold uppercase mt-2">Photos, PDF, Word, Excel (10 Mo max)</span>
              </>
            )}
            <input 
              type="file" 
              multiple 
              accept="image/*,.pdf,.doc,.docx,.xls,.xlsx,.odt,.ods"
              onChange={e => { void handleUpload(e.target.files); e.target.value = ''; }} 
              className="hidden" 
              disabled={uploading} 
            />
          </label>

          <div className="pt-4 border-t border-surface-border flex gap-4">
             <div className="flex-1 flex items-center gap-3">
                <div className="w-10 h-10 rounded-xl bg-surface-input flex items-center justify-center shrink-0">
                   <Smartphone className="w-5 h-5 text-content-muted" />
                </div>
                <div>
                   <p className="text-[10px] font-black text-content-muted uppercase tracking-widest leading-none">Mobile First</p>
                   <p className="text-xs font-medium text-content-secondary mt-1">Prenez directement des photos</p>
                </div>
             </div>
          </div>
        </div>

        <p className="text-center text-[10px] text-content-muted uppercase font-bold tracking-[0.2em]">
          Propulsé par ELM • Technologie Chiffrée
        </p>

      </div>
    </div>
  );
}
