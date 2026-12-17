import { create } from 'zustand';
import { exportInstagramCarousel, exportSlide, type ExportOptions, type HDRExportReport } from '@/lib/export';
import { useToasts } from '@/store/toasts';
import { useDocumentStore } from './documentStore';
import { useEditorSession } from './sessionStore';
import { editorActivity } from './activity';

export type { HDRExportReport };
export type ExportSettings = Pick<ExportOptions, 'format' | 'quality' | 'pixelRatio' | 'animation'>;
export const DEFAULT_EXPORT_SETTINGS: ExportSettings = { format: 'png', quality: .92, pixelRatio: 1, animation: 'auto' };

interface ExportState {
  projectId: string | null;
  exporting: boolean;
  cancelling: boolean;
  progress: string;
  fraction: number | null;
  error: string | null;
  outcome: 'idle' | 'complete' | 'cancelled';
  lastFiles: File[];
  lastHDRReport: HDRExportReport | null;
  settings: ExportSettings;
  setSettings: (settings: Partial<ExportSettings>) => void;
  cancel: () => void;
  exportCurrentSlide: (options?: Partial<ExportOptions>) => Promise<void>;
  exportCarousel: (options?: Partial<ExportOptions>) => Promise<void>;
}

let controller: AbortController | null = null;

export const useExport = create<ExportState>((set, get) => {
  const run = async (kind: 'slide' | 'carousel', options: Partial<ExportOptions> = {}) => {
    if (get().exporting) return;
    const doc = useDocumentStore.getState().doc;
    const index = Math.max(0, doc.slideOrder.indexOf(useEditorSession.getState().selectedSlideId));
    const job = new AbortController();
    controller = job;
    const releaseActivity = editorActivity.begin();
    set({ projectId: doc.id, exporting: true, cancelling: false, progress: 'Preparing…', fraction: null, error: null, outcome: 'idle', lastFiles: [], lastHDRReport: null });
    const report = (progress: string, fraction?: number) => {
      if (!job.signal.aborted) set({ progress, fraction: fraction ?? null });
    };
    try {
      const request = { ...options, signal: job.signal };
      let files: File[] = [];
      let lastHDRReport: HDRExportReport | null = null;
      if (kind === 'carousel') {
        const result = await exportInstagramCarousel(doc, report, request);
        files = Array.isArray(result) ? result : result?.files ?? [];
        lastHDRReport = result && !Array.isArray(result) ? result.hdrReport ?? null : null;
      } else {
        files = (await exportSlide(doc, index, request, report)) ?? [];
        lastHDRReport = request.format === 'hdr' ? { hdrSlides: [index], sdrSlides: [], videoSlides: [] } : null;
      }
      if (job.signal.aborted) throw new DOMException('Export cancelled.', 'AbortError');
      set({ outcome: 'complete', lastFiles: files, lastHDRReport });
      if (useDocumentStore.getState().doc.id === doc.id) useToasts.getState().addToast('Your download is ready.', 'success');
    } catch (error) {
      if (job.signal.aborted || (error instanceof Error && error.name === 'AbortError')) set({ outcome: 'cancelled' });
      else {
        const message = error instanceof Error ? error.message : 'Export failed. Please try again.';
        set({ error: message });
        if (useDocumentStore.getState().doc.id === doc.id) useToasts.getState().addToast(message, 'error');
      }
    } finally {
      controller = null;
      set({ exporting: false, cancelling: false, progress: '', fraction: null });
      releaseActivity();
    }
  };
  return {
    projectId: null, exporting: false, cancelling: false, progress: '', fraction: null, error: null, outcome: 'idle', lastFiles: [], lastHDRReport: null,
    settings: DEFAULT_EXPORT_SETTINGS,
    setSettings: (settings) => set({ settings: { ...get().settings, ...settings }, lastFiles: [], lastHDRReport: null }),
    cancel: () => {
      if (!controller) return;
      set({ cancelling: true, progress: 'Cancelling…' });
      controller.abort();
    },
    exportCurrentSlide: (options) => run('slide', options),
    exportCarousel: (options) => run('carousel', options),
  };
});
