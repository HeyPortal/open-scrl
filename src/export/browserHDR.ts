import type { ImageLayer, ProjectDocumentV2 } from '@/types';
import { assetRepository } from '@/assets/indexeddb/IndexedDbAssetRepository';
import { compileScene } from '@/core/scene/compileScene';
import { getSlideViewport } from '@/core/document/coordinates';
import { isTransparentColor } from '@/render/paint/color';
import { paintBackground, paintLayer, paintLayerShadow } from '@/render/paint/layers';
import { loadInterFonts } from '@/render/fonts/inter';
import { ensureLayerFonts } from '@/render/fonts/families';
import { renderProjectSlides } from './ExportController';
import { createHeifSession, decodeGainMap, surface, type HeifSession } from './gainmap/decode';
import { COMMON_STOPS, linear, NoVisibleHDRError, OUTPUT_OFFSET, outputMetadata, rgb, type GainMetadata } from './gainmap/metadata';
import { encodeGainJPEG, parseGainJPEG } from './gainmap/jpeg';

export interface BrowserHDROptions { quality?: number; heifSession?: HeifSession }

const HDR_LINEAR_MIN = 1.05;
const SRGB_LINEAR = Float64Array.from({ length: 256 }, (_, i) => linear(i / 255));
const WORKING_SCALE = Float64Array.from({ length: 256 }, (_, i) => 2 ** (i / 255 * COMMON_STOPS));

export function jpegBlob(canvas: HTMLCanvasElement, quality = .95) {
  return new Promise<Blob>((resolve, reject) => canvas.toBlob(b => b ? resolve(b) : reject(new Error('JPEG encoding failed.')), 'image/jpeg', quality));
}
function grayByte(data: Uint8ClampedArray, p: number) {
  const r = data[p], g = data[p + 1], b = data[p + 2];
  return r === g && g === b ? r : Math.round(.2126 * r + .7152 * g + .0722 * b);
}
/** Robust peak gain (log2 stops) across HDR-contributing pixels, ignoring isolated spikes. */
export function peakGain(gain: Uint8ClampedArray, sdr: Uint8ClampedArray, percentile = .995): number {
  const hist = new Uint32Array(256);
  let boosted = 0;
  for (let p = 0; p < gain.length; p += 4) {
    const g = grayByte(gain, p);
    if (g === 0) continue;
    const scale = WORKING_SCALE[g];
    let hdr = false;
    for (let c = 0; c < 3; c++) {
      const s = sdr[p + c];
      if (s > 0 && (SRGB_LINEAR[s] + OUTPUT_OFFSET) * scale - OUTPUT_OFFSET > HDR_LINEAR_MIN) { hdr = true; break; }
    }
    if (hdr) { hist[g]++; boosted++; }
  }
  if (!boosted) return 0;
  const target = Math.floor((boosted - 1) * percentile);
  let seen = 0;
  for (let bin = 1; bin < 256; bin++) {
    seen += hist[bin];
    if (seen > target) return bin / 255 * COMMON_STOPS;
  }
  return COMMON_STOPS;
}
/** Rescale working gain values from [0, peak] onto [0, 255] and collapse to single-channel grayscale. */
export function rescaleGain(data: Uint8ClampedArray, peak: number): void {
  const peakBin = peak / COMMON_STOPS * 255;
  if (peakBin <= 0) return;
  const lut = new Uint8Array(256);
  for (let i = 0; i < 256; i++) lut[i] = Math.min(255, Math.round(i / peakBin * 255));
  for (let p = 0; p < data.length; p += 4) {
    const v = lut[grayByte(data, p)];
    data[p] = data[p + 1] = data[p + 2] = v;
    data[p + 3] = 255;
  }
}
export const noHDR = (base?: Blob) => new NoVisibleHDRError(undefined, base);
export function hasHDR(gain: Uint8ClampedArray, sdr: Uint8ClampedArray, metadata: GainMetadata = outputMetadata): boolean {
  if (metadata.gainMapMax.every(v => v <= 0)) return false;
  const totalPixels = gain.length >>> 2;
  if (!totalPixels) return false;
  const minPixels = Math.max(1, Math.min(64, Math.floor(totalPixels * .0005)));
  const scales = [0, 1, 2].map(c => {
    const table = new Float64Array(256);
    const min = metadata.gainMapMin[c], span = metadata.gainMapMax[c] - min, invGamma = 1 / metadata.gamma[c];
    for (let i = 0; i < 256; i++) table[i] = 2 ** (min + span * (i > 0 ? (i / 255) ** invGamma : 0));
    return table;
  });
  let boosted = 0;
  for (let p = 0; p < gain.length; p += 4) {
    for (let c = 0; c < 3; c++) {
      const s = sdr[p + c], g = gain[p + c];
      if (s > 0 && g > 0 && (SRGB_LINEAR[s] + metadata.offsetSdr[c]) * scales[c][g] - metadata.offsetHdr[c] > HDR_LINEAR_MIN) {
        if (++boosted >= minPixels) return true;
        break;
      }
    }
  }
  return false;
}
export async function renderBrowserHDRSlide(doc: ProjectDocumentV2, index: number, ratio: 1 | 2, signal?: AbortSignal, options?: BrowserHDROptions): Promise<Blob> {
  const { width, height } = doc.format;
  const w = width * ratio, h = height * ratio;
  const quality = options?.quality ?? .95;
  const ownSession = !options?.heifSession;
  const heifSession = options?.heifSession ?? createHeifSession();
  const { canvas, ctx } = surface(w, h);
  ctx.scale(ratio, ratio); ctx.fillStyle = '#000'; ctx.fillRect(0, 0, width, height);
  const scratch = surface(w, h);
  scratch.ctx.scale(ratio, ratio);
  const aborted = () => { if (signal?.aborted) throw new DOMException('Export cancelled.', 'AbortError'); };
  // Paint an overlay's alpha with black, attenuating the underlying boost exactly
  // where the SDR painter draws text, borders, shadows, translucent fills, etc.
  const overlay = (paint: (c: CanvasRenderingContext2D) => void) => {
    const c = scratch.ctx;
    c.clearRect(0, 0, width, height); paint(c);
    c.save(); c.globalCompositeOperation = 'source-in'; c.fillStyle = '#000'; c.fillRect(0, 0, width, height); c.restore();
    ctx.save(); ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.drawImage(scratch.canvas, 0, 0); ctx.restore();
  };
  let found = false;
  const photo = async (layer: ImageLayer | null, id: string, x = 0) => {
    aborted();
    const source = await assetRepository.readSource(id), preview = await assetRepository.readOriginal(id);
    if (!source || !preview) throw new Error('An original photo is missing. Restore a project backup.');
    const gain = await decodeGainMap(source, preview, signal, heifSession);
    aborted();
    found ||= gain !== null;
    if (!layer) {
      try {
        const bg = doc.slides[doc.slideOrder[index]].background;
        // Gain canvas starts at #000 (zero boost), so an SDR background needs no cover/blur work.
        if (bg.kind !== 'image' || !gain) return;
        paintBackground(ctx, { ...bg, color: '#000' }, width, height, { key: `hdr:${id}`, source: gain, width: gain.width, height: gain.height });
      } finally { if (gain) { gain.width = 1; gain.height = 1; } }
      return;
    }
    const hasShadow = Boolean(layer.shadow && layer.shadow.opacity > 0 && !isTransparentColor(layer.shadow.color));
    const hasStroke = (layer.strokeWidth ?? 0) > 0 && !isTransparentColor(layer.stroke);
    const bitmap = hasShadow || !gain ? await createImageBitmap(preview) : null;
    try {
      // Shadows precede the photo, and borders follow it, just as in paintLayer.
      if (hasShadow && bitmap) {
        overlay(c => {
          c.save(); c.translate(x + layer.x + layer.width / 2, layer.y + layer.height / 2);
          c.rotate(layer.rotation * Math.PI / 180); c.translate(-layer.width / 2, -layer.height / 2); c.globalAlpha = layer.opacity;
          paintLayerShadow(c, layer, { source: bitmap, width: bitmap.width, height: bitmap.height }); c.restore();
        });
      }
      // Use the real photo alpha for SDR images, including transparent PNGs.
      if (!gain) overlay(c => paintLayer(c, { ...layer, shadow: null, strokeWidth: 0 }, x, { source: bitmap!, width: bitmap!.width, height: bitmap!.height }));
      else paintLayer(ctx, { ...layer, shadow: null, strokeWidth: 0 }, x, { source: gain, width: gain.width, height: gain.height });
      if (hasStroke) overlay(c => paintLayer(c, { ...layer, shadow: null }, x));
    } finally { bitmap?.close(); if (gain) { gain.width = 1; gain.height = 1; } }
  };
  try {
    const slide = doc.slides[doc.slideOrder[index]];
    const viewport = getSlideViewport(doc, doc.slideOrder[index])!;
    const scene = compileScene(doc, viewport);
    if (scene.some(({ layer }) => layer.kind === 'text' && (layer.fontFamily === 'Inter' || layer.fontFamily === 'Inter Variable'))) {
      await loadInterFonts();
    }
    await ensureLayerFonts(scene.map((item) => item.layer));
    aborted();
    if (slide.background.kind === 'image' && slide.background.assetId) await photo(null, slide.background.assetId);
    for (const item of scene) {
      const layer = item.layer;
      if (!layer.visible || layer.opacity <= 0 || layer.width <= 0 || layer.height <= 0) continue;
      const x = item.bounds.x - layer.x - index * width;
      if (layer.kind === 'image') { if (layer.assetId) await photo(layer, layer.assetId, x); }
      else overlay(c => paintLayer(c, layer, x));
    }
    if (!found) throw noHDR();
    const [base] = await renderProjectSlides(doc, [index], { format: 'jpeg', quality, pixelRatio: ratio, signal });
    aborted();
    const bitmap = await createImageBitmap(base);
    try { scratch.ctx.setTransform(1, 0, 0, 1, 0, 0); scratch.ctx.drawImage(bitmap, 0, 0); } finally { bitmap.close(); }
    const gainImage = ctx.getImageData(0, 0, w, h);
    const sdrData = scratch.ctx.getImageData(0, 0, w, h).data;
    if (!hasHDR(gainImage.data, sdrData, outputMetadata)) throw noHDR(base);
    const peak = peakGain(gainImage.data, sdrData);
    if (peak <= 0) throw noHDR(base);
    rescaleGain(gainImage.data, peak);
    ctx.putImageData(gainImage, 0, 0);
    const encoded = await encodeGainJPEG(base, await jpegBlob(canvas), w, h, { ...outputMetadata, gainMapMax: rgb(peak), hdrCapacityMax: peak });
    aborted();
    // Parse the produced MPF/metadata and decode the actual lossy gain JPEG. A
    // metadata-only check would accept an all-black map or hidden HDR layers.
    const parsed = parseGainJPEG(encoded, { strict: true });
    if (!parsed) throw new Error('HDR validation failed. No SDR substitution was made.');
    const check = await createImageBitmap(new Blob([parsed.gain]), { colorSpaceConversion: 'none' });
    try { ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.drawImage(check, 0, 0); } finally { check.close(); }
    if (!hasHDR(ctx.getImageData(0, 0, w, h).data, sdrData, parsed.metadata)) throw new Error('HDR validation failed. No SDR substitution was made.');
    return new Blob([encoded], { type: 'image/jpeg' });
  } finally {
    if (ownSession) heifSession.dispose();
    canvas.width = canvas.height = scratch.canvas.width = scratch.canvas.height = 1;
  }
}
