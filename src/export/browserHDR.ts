import type { ImageLayer, ProjectDocumentV2 } from '@/types';
import { assetRepository } from '@/assets/indexeddb/IndexedDbAssetRepository';
import { compileScene } from '@/core/scene/compileScene';
import { getSlideViewport } from '@/core/document/coordinates';
import { paintBackground, paintLayer, paintLayerShadow } from '@/render/paint/layers';
import { renderProjectSlides } from './ExportController';
import { decodeGainMap, surface } from './gainmap/decode';
import { COMMON_STOPS, linear, outputMetadata } from './gainmap/metadata';
import { encodeGainJPEG, parseGainJPEG } from './gainmap/jpeg';

export function jpegBlob(canvas: HTMLCanvasElement) {
  return new Promise<Blob>((resolve, reject) => canvas.toBlob(b => b ? resolve(b) : reject(new Error('JPEG encoding failed.')), 'image/jpeg', .95));
}
export function maximumGain(data: Uint8ClampedArray) {
  let max = 0;
  for (let p = 0; p < data.length; p += 4) max = Math.max(max, data[p], data[p + 1], data[p + 2]);
  return max / 255 * COMMON_STOPS;
}
export const noHDR = () => new Error('This slide has no visible HDR highlights. No SDR substitution was made.');
export function hasHDR(gain: Uint8ClampedArray, sdr: Uint8ClampedArray) {
  for (let p = 0; p < gain.length; p += 4) for (let c = 0; c < 3; c++) {
    if (gain[p + c] > 0 && linear(sdr[p + c] / 255) * 2 ** (gain[p + c] / 255 * COMMON_STOPS) > 1.01) return true;
  }
  return false;
}
export async function renderBrowserHDRSlide(doc: ProjectDocumentV2, index: number, ratio: 1 | 2, signal?: AbortSignal): Promise<Blob> {
  const { width, height } = doc.format;
  const w = width * ratio, h = height * ratio;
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
    const gain = await decodeGainMap(source, preview, signal);
    aborted();
    found ||= gain !== null;
    const bitmap = await createImageBitmap(preview);
    try {
      if (!layer) {
        const bg = doc.slides[doc.slideOrder[index]].background;
        if (bg.kind !== 'image') return;
        // A zero-boost SDR background is opaque and the same cover/blur painter
        // applies to the normalized gain image. Dimming attenuates the boost.
        const media = gain ?? surface(bitmap.width, bitmap.height).canvas;
        if (!gain) { const c = media.getContext('2d')!; c.fillStyle = '#000'; c.fillRect(0, 0, media.width, media.height); }
        paintBackground(ctx, { ...bg, color: '#000' }, width, height, { key: `hdr:${id}`, source: media, width: media.width, height: media.height });
      } else {
        // Shadows precede the photo, and borders follow it, just as in paintLayer.
        overlay(c => {
          c.save(); c.translate(x + layer.x + layer.width / 2, layer.y + layer.height / 2);
          c.rotate(layer.rotation * Math.PI / 180); c.translate(-layer.width / 2, -layer.height / 2); c.globalAlpha = layer.opacity;
          paintLayerShadow(c, layer, { source: bitmap, width: bitmap.width, height: bitmap.height }); c.restore();
        });
        const media = gain ?? surface(1, 1).canvas;
        if (!gain) { const c = media.getContext('2d')!; c.fillStyle = '#000'; c.fillRect(0, 0, 1, 1); }
        // Use the real photo alpha for SDR images, including transparent PNGs.
        if (!gain) overlay(c => paintLayer(c, { ...layer, shadow: null, strokeWidth: 0 }, x, { source: bitmap, width: bitmap.width, height: bitmap.height }));
        else paintLayer(ctx, { ...layer, shadow: null, strokeWidth: 0 }, x, { source: media, width: media.width, height: media.height });
        overlay(c => paintLayer(c, { ...layer, shadow: null }, x));
      }
    } finally { bitmap.close(); if (gain) { gain.width = 1; gain.height = 1; } }
  };
  try {
    const slide = doc.slides[doc.slideOrder[index]];
    if (slide.background.kind === 'image' && slide.background.assetId) await photo(null, slide.background.assetId);
    const viewport = getSlideViewport(doc, doc.slideOrder[index])!;
    for (const item of compileScene(doc, viewport)) {
      const layer = item.layer;
      if (!layer.visible || layer.opacity <= 0 || layer.width <= 0 || layer.height <= 0) continue;
      const x = item.bounds.x - layer.x - index * width;
      if (layer.kind === 'image') { if (layer.assetId) await photo(layer, layer.assetId, x); }
      else overlay(c => paintLayer(c, layer, x));
    }
    if (!found) throw noHDR();
    const [base] = await renderProjectSlides(doc, [index], { format: 'jpeg', quality: .95, pixelRatio: ratio, signal });
    aborted();
    const bitmap = await createImageBitmap(base);
    try { scratch.ctx.setTransform(1, 0, 0, 1, 0, 0); scratch.ctx.drawImage(bitmap, 0, 0); } finally { bitmap.close(); }
    if (!hasHDR(ctx.getImageData(0, 0, w, h).data, scratch.ctx.getImageData(0, 0, w, h).data)) throw noHDR();
    const encoded = await encodeGainJPEG(base, await jpegBlob(canvas), w, h, { ...outputMetadata, hdrCapacityMax: maximumGain(ctx.getImageData(0, 0, w, h).data) });
    aborted();
    // Parse the produced MPF/metadata and decode the actual lossy gain JPEG. A
    // metadata-only check would accept an all-black map or hidden HDR layers.
    const parsed = parseGainJPEG(encoded);
    if (!parsed) throw new Error('HDR validation failed. No SDR substitution was made.');
    const check = await createImageBitmap(new Blob([parsed.gain]), { colorSpaceConversion: 'none' });
    try { ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.drawImage(check, 0, 0); } finally { check.close(); }
    if (!hasHDR(ctx.getImageData(0, 0, w, h).data, scratch.ctx.getImageData(0, 0, w, h).data)) throw new Error('HDR validation failed. No SDR substitution was made.');
    return new Blob([encoded], { type: 'image/jpeg' });
  } finally { canvas.width = canvas.height = scratch.canvas.width = scratch.canvas.height = 1; }
}
