import type { ProjectDocumentV2 } from '@/types';
import { inspectSlideVideo } from './video';
import { NoVisibleHDRError, UnsupportedHDRInput } from './gainmap/metadata';
import { createHeifSession, type HeifSession } from './gainmap/decode';

export { createHeifSession, NoVisibleHDRError, type HeifSession };
export interface HDRCapabilities { hdr: boolean; format?: string; error?: string }
export interface RenderHDROptions { quality?: number; heifSession?: HeifSession }
export async function hdrCapabilities(): Promise<HDRCapabilities> {
  const hdr = typeof document !== 'undefined' && typeof createImageBitmap === 'function' && typeof Worker !== 'undefined' && typeof WebAssembly !== 'undefined';
  return hdr ? { hdr: true, format: 'jpeg-gain-map' } : { hdr: false, error: 'HDR export requires browser canvas, image decoding, workers and WebAssembly. No SDR substitution is made.' };
}
export async function renderHDRSlide(doc: ProjectDocumentV2, index: number, pixelRatio: 1 | 2 = 1, signal?: AbortSignal, options?: RenderHDROptions): Promise<Blob> {
  if (signal?.aborted) throw new DOMException('Export cancelled.', 'AbortError');
  const sid = doc.slideOrder[index];
  if (!doc.slides[sid]) throw new Error('Select a slide to export.');
  if ((await inspectSlideVideo(doc, sid)).animated) throw new Error('HDR photo export cannot include video or animated GIFs.');
  if (doc.format.width * doc.format.height * pixelRatio ** 2 > 24_000_000) throw new Error('HDR export exceeds the 24 megapixel limit.');
  try {
    const { renderBrowserHDRSlide } = await import('./browserHDR');
    return await renderBrowserHDRSlide(doc, index, pixelRatio, signal, options);
  } catch (error) {
    if (!(error instanceof UnsupportedHDRInput)) throw error;
    // Optional dev-only enhancement for ISO HEIC/tmap and HDR formats that the
    // browser extractor cannot interpret. Static builds never require this API.
    if (import.meta.env.DEV) {
      const native = await import('./nativeHDR');
      if ((await native.hdrCapabilities()).hdr) return native.renderNativeHDRSlide(doc, index, pixelRatio, signal);
    }
    throw error;
  }
}
