import { useEffect, useMemo, useState, type FormEvent } from 'react';
import { useEditor } from '@/store/editor';
import { useEditorSession } from '@/editor/sessionStore';
import { useExport, type ExportSettings, type HDRExportReport } from '@/editor/exportStore';
import { useToasts } from '@/store/toasts';
import { hdrCapabilities, type HDRCapabilities } from '@/export/hdr';
import { inspectSlideVideo } from '@/export/video';
import type { ProjectDocumentV2 } from '@/types';

export type ExportScope = 'all' | 'current' | 'chosen';

export interface DerivedExportPlan {
  isHdr: boolean;
  hdrUnavailable: boolean;
  single: boolean;
  stillsOnly: boolean;
  stillCount: number;
  videoCount: number;
  width: number;
  height: number;
  safe: string;
  extension: 'mp4' | 'png' | 'jpg';
  downloadName: string;
  action: string;
  imagesLocked: boolean;
  kind: 'Adaptive HDR JPEG' | 'JPEG' | 'PNG';
  hdrSummary: string;
  hdrNote: string;
  mobileHdrNote: string | null;
  compactSummary: string;
}

const slideList = (indexes: number[]) => `${indexes.length === 1 ? 'slide' : 'slides'} ${indexes.map((index) => index + 1).join(', ')}`;

/** Pure derived values shared by the desktop export dialog and mobile export page. */
export function deriveExportPlan(input: {
  format: Pick<ProjectDocumentV2['format'], 'width' | 'height'>;
  scope: ExportScope;
  indexes: readonly number[];
  fileName: string;
  settings: ExportSettings;
  animatedCount: number;
  checking: boolean;
  capabilities: HDRCapabilities | null;
  report: HDRExportReport | null;
}): DerivedExportPlan {
  const { format, scope, indexes, fileName, settings, animatedCount, checking, capabilities, report } = input;
  const isHdr = settings.format === 'hdr';
  const hdrUnavailable = isHdr && !capabilities?.hdr;
  const single = scope === 'current';
  // HDR carousels keep animated slides as MP4 (like the Mac app); a single HDR slide is always a still.
  const stillsOnly = settings.animation === 'still' || (isHdr && single);
  const stillCount = stillsOnly ? indexes.length : indexes.length - animatedCount;
  const videoCount = stillsOnly ? 0 : animatedCount;
  const width = format.width * settings.pixelRatio;
  const height = format.height * settings.pixelRatio;
  const safe = fileName.trim().replace(/[^a-z0-9-_]+/gi, '_') || 'project';
  const extension = videoCount ? 'mp4' : settings.format === 'png' ? 'png' : 'jpg';
  const downloadName = single
    ? `${safe}_${String((indexes[0] ?? 0) + 1).padStart(2, '0')}${isHdr ? '_HDR' : ''}.${extension}`
    : `${safe}${isHdr ? '_HDR' : ''}_instagram.zip`;
  const action = single ? 'Save this slide' : scope === 'chosen' ? 'Export selected slides' : 'Export carousel';
  const imagesLocked = !checking && stillCount === 0;
  const kind = isHdr ? 'Adaptive HDR JPEG' : settings.format === 'jpeg' ? 'JPEG' : 'PNG';
  const hdrSummary = !single && report ? [
    report.hdrSlides.length > 0 && `HDR: ${slideList(report.hdrSlides)}`,
    report.sdrSlides.length > 0 && `Standard: ${slideList(report.sdrSlides)}`,
    report.videoSlides.length > 0 && `MP4: ${slideList(report.videoSlides)}`,
  ].filter(Boolean).join(' · ') : '';
  const hdrNote = capabilities === null
    ? 'Checking HDR export support…'
    : capabilities.hdr
      ? (!isHdr ? 'HDR keeps the bright highlights of iPhone and other HDR photos. The editor shows a standard preview.'
        : single ? 'Saves a JPEG with an HDR gain map. This slide needs an HDR photo with visible highlights.'
          : 'Slides with HDR photos save as JPEGs with an HDR gain map. Other slides save as standard JPEGs, and animations as MP4.')
      : (capabilities.error || 'This browser can’t export HDR. PNG and JPEG exports still work.');
  const mobileHdrNote = capabilities !== null && !capabilities.hdr
    ? (capabilities.error || 'HDR export isn’t supported in this browser.')
    : isHdr && capabilities?.hdr
      ? (single ? 'Saves a JPEG with an HDR gain map for bright highlights.' : 'HDR photos save with a gain map; other slides save as standard JPEG.')
      : null;

  let compactSummary: string;
  if (checking) {
    compactSummary = 'Checking slides…';
  } else if (indexes.length === 0) {
    compactSummary = 'Choose at least one slide';
  } else {
    const stillUnit = isHdr ? 'HDR JPEG' : settings.format === 'jpeg' ? 'JPEG' : 'PNG';
    const counts = [
      stillCount > 0 ? `${stillCount} ${stillUnit}${stillCount === 1 ? '' : 's'}` : null,
      videoCount > 0 ? `${videoCount} MP4${videoCount === 1 ? '' : 's'}` : null,
    ].filter(Boolean).join(' + ');
    const dims = stillCount > 0 ? `${width} × ${height}` : `${format.width} × ${format.height}`;
    compactSummary = [counts, dims, !single ? 'ZIP' : null].filter(Boolean).join(' · ');
  }

  return {
    isHdr, hdrUnavailable, single, stillsOnly, stillCount, videoCount,
    width, height, safe, extension, downloadName, action, imagesLocked,
    kind, hdrSummary, hdrNote, mobileHdrNote, compactSummary,
  };
}

/** Shared export state, inspection, HDR capabilities, and submit/share handlers. */
export function useExportPlan() {
  const doc = useEditor((s) => s.doc);
  const current = useEditorSession((s) => s.selectedSlideId);
  const job = useExport();
  const ownJob = job.projectId === doc.id;
  const busyElsewhere = job.exporting && !ownJob;
  const state = ownJob ? job : {
    ...job, exporting: false, cancelling: false, progress: '', fraction: null,
    error: null, outcome: 'idle' as const, lastFiles: [], lastHDRReport: null,
  };
  const toast = useToasts((s) => s.addToast);
  const [scope, setScope] = useState<ExportScope>('all');
  const [chosen, setChosen] = useState(() => new Set(doc.slideOrder));
  const [fileName, setFileName] = useState(doc.name);
  const [animatedCount, setAnimatedCount] = useState(0);
  const [checking, setChecking] = useState(true);
  const [inspectionError, setInspectionError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);
  const [localError, setLocalError] = useState<string | null>(null);
  const [capabilities, setCapabilities] = useState<HDRCapabilities | null>(null);

  const indexes = useMemo(() => doc.slideOrder.flatMap((slideId, index) => (
    scope === 'all' || (scope === 'current' ? slideId === current : chosen.has(slideId)) ? [index] : []
  )), [doc.slideOrder, scope, current, chosen]);
  const included = useMemo(() => new Set(indexes), [indexes]);

  useEffect(() => {
    const current = useExport.getState();
    if (!current.exporting && current.projectId === doc.id) {
      useExport.setState({ error: null, outcome: 'idle', lastFiles: [], lastHDRReport: null });
    }
  }, [doc.id]);
  useEffect(() => {
    let active = true;
    void hdrCapabilities().then((result) => { if (active) setCapabilities(result); });
    return () => { active = false; };
  }, []);
  useEffect(() => {
    let cancelled = false;
    setChecking(true);
    setInspectionError(null);
    void Promise.all(indexes.map((index) => inspectSlideVideo(doc, doc.slideOrder[index]))).then((slides) => {
      if (!cancelled) { setAnimatedCount(slides.filter((slide) => slide.animated).length); setChecking(false); }
    }, () => {
      if (!cancelled) { setInspectionError('Could not check the selected slides. Try again.'); setChecking(false); }
    });
    return () => { cancelled = true; };
  }, [doc, indexes, attempt]);

  const settings = state.settings;
  const derived = deriveExportPlan({
    format: doc.format,
    scope,
    indexes,
    fileName,
    settings,
    animatedCount,
    checking,
    capabilities,
    report: state.lastHDRReport,
  });

  const error = localError ?? state.error ?? inspectionError;
  const shareFiles = state.lastFiles ?? [];
  const canShare = !state.exporting && state.outcome === 'complete' && !error && shareFiles.length > 0 && typeof navigator !== 'undefined' && typeof navigator.canShare === 'function' && navigator.canShare({ files: shareFiles });

  const submit = async (event?: FormEvent) => {
    event?.preventDefault();
    if (job.exporting || checking || indexes.length === 0 || inspectionError || derived.hdrUnavailable) return;
    setLocalError(null);
    const options = { ...settings, fileName, slideIndexes: indexes };
    try {
      if (derived.single) await state.exportCurrentSlide(options);
      else await state.exportCarousel(options);
    } catch (err) {
      setLocalError(err instanceof Error ? err.message : 'Export failed. Please try again.');
    }
  };

  const toggle = (slideId: string, on: boolean) => setChosen((previous) => {
    const next = new Set(previous);
    if (on) next.add(slideId);
    else next.delete(slideId);
    return next;
  });

  const selectAll = () => setChosen(new Set(doc.slideOrder));
  const clearChosen = () => setChosen(new Set());
  const retryInspection = () => setAttempt((value) => value + 1);
  const resetOutcome = () => {
    setLocalError(null);
    if (ownJob && !useExport.getState().exporting && useExport.getState().outcome !== 'idle') {
      useExport.setState({ error: null, outcome: 'idle', lastFiles: [], lastHDRReport: null });
    }
  };

  const share = async () => {
    if (!canShare || useEditor.getState().doc.id !== doc.id || useExport.getState().lastFiles !== shareFiles) return;
    try { await navigator.share({ files: shareFiles }); }
    catch (err) { if (!(err instanceof DOMException && err.name === 'AbortError')) toast('Sharing failed. Use Download instead.', 'error'); }
  };

  return {
    doc,
    state,
    settings,
    scope,
    setScope,
    chosen,
    setChosen,
    toggle,
    selectAll,
    clearChosen,
    fileName,
    setFileName,
    animatedCount,
    checking,
    inspectionError,
    retryInspection,
    capabilities,
    indexes,
    included,
    error,
    busyElsewhere,
    shareFiles,
    canShare,
    share,
    submit,
    resetOutcome,
    ...derived,
  };
}
