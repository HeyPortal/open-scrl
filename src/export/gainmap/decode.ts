import { orientPixels } from './orientation';
import { COMMON_STOPS, linear, MAX_PIXELS, normalizeGainRGB, OUTPUT_OFFSET, UnsupportedHDRInput } from './metadata';
import { parseGainJPEG } from './jpeg';
import type { GainPixels } from './heif';

const SRGB_LINEAR = Float64Array.from({ length: 256 }, (_, i) => linear(i / 255));

export function surface(width: number, height: number) {
  const canvas = document.createElement('canvas'); canvas.width = width; canvas.height = height;
  const ctx = canvas.getContext('2d', { willReadFrequently: true });
  if (!ctx) throw new Error('Canvas unavailable.');
  return { canvas, ctx };
}
export interface HeifSession {
  decode(bytes: ArrayBuffer, signal?: AbortSignal): Promise<GainPixels | null>;
  dispose(): void;
}
/** Reuse one HEIC worker across an export job; terminate on dispose, error or abort. */
export function createHeifSession(): HeifSession {
  let worker: Worker | null = null;
  const dispose = () => { worker?.terminate(); worker = null; };
  return {
    decode(bytes: ArrayBuffer, signal?: AbortSignal): Promise<GainPixels | null> {
      if (signal?.aborted) { dispose(); return Promise.reject(new DOMException('Export cancelled.', 'AbortError')); }
      if (!worker) worker = new Worker(new URL('./heif.worker.ts', import.meta.url), { type: 'module' });
      const current = worker;
      return new Promise((resolve, reject) => {
        const cleanup = () => {
          signal?.removeEventListener('abort', abort);
          current.onmessage = null; current.onerror = null; current.onmessageerror = null;
        };
        const fail = (error: Error) => { cleanup(); dispose(); reject(error); };
        const abort = () => fail(new DOMException('Export cancelled.', 'AbortError'));
        signal?.addEventListener('abort', abort, { once: true });
        current.onerror = (event) => { event.preventDefault(); fail(new Error(event.message || 'HEIC decoder failed.')); };
        current.onmessageerror = () => fail(new Error('Could not read the HEIC decoder response.'));
        current.onmessage = (event: MessageEvent<{ result?: GainPixels | null; error?: string; unsupported?: boolean }>) => {
          cleanup();
          if (event.data.error) reject(event.data.unsupported ? new UnsupportedHDRInput(event.data.error) : new Error(event.data.error));
          else resolve(event.data.result ?? null);
        };
        current.postMessage(bytes, [bytes]);
      });
    },
    dispose,
  };
}
export async function decodeGainMap(source: Blob, preview: Blob, signal?: AbortSignal, session?: HeifSession): Promise<HTMLCanvasElement | null> {
  const bytes = new Uint8Array(await source.arrayBuffer());
  const container = new TextDecoder().decode(bytes.subarray(4, 12));
  if (container.startsWith('ftyp')) {
    const owned = !session;
    const heifSession = session ?? createHeifSession();
    let result: GainPixels | null;
    try { result = await heifSession.decode(bytes.buffer, signal); } finally { if (owned) heifSession.dispose(); }
    if (!result) return null;
    if (result.width < 1 || result.height < 1 || result.width * result.height > MAX_PIXELS) {
      throw new Error('HEIC gain map exceeds the decode limit.');
    }
    const { canvas, ctx } = surface(result.width, result.height);
    const base = await createImageBitmap(preview);
    try {
      ctx.drawImage(base, 0, 0, canvas.width, canvas.height);
      const sdr = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
      const pixels = new ImageData(result.data, result.width, result.height);
      for (let p = 0; p < pixels.data.length; p += 4) {
        const g = pixels.data[p];
        if (g === 0) continue;
        const gain = 2 ** (g / 255 * COMMON_STOPS);
        const sdrY = .2126 * SRGB_LINEAR[sdr[p]] + .7152 * SRGB_LINEAR[sdr[p + 1]] + .0722 * SRGB_LINEAR[sdr[p + 2]];
        const outLog = Math.log2(Math.max(1, (sdrY * gain + OUTPUT_OFFSET) / (sdrY + OUTPUT_OFFSET)));
        const value = Math.min(255, Math.round(255 * Math.min(1, outLog / COMMON_STOPS)));
        pixels.data[p] = pixels.data[p + 1] = pixels.data[p + 2] = value;
        pixels.data[p + 3] = 255;
      }
      ctx.putImageData(pixels, 0, 0);
    } finally { base.close(); }
    return canvas;
  }
  const jpeg = parseGainJPEG(bytes);
  if (!jpeg) return null;
  const decoded = await createImageBitmap(new Blob([jpeg.gain]), { colorSpaceConversion: 'none' });
  let raw: ReturnType<typeof surface>;
  try {
    if (decoded.width < 1 || decoded.height < 1 || decoded.width * decoded.height > MAX_PIXELS) {
      throw new Error('JPEG gain map exceeds the decode limit.');
    }
    raw = surface(decoded.width, decoded.height);
    raw.ctx.drawImage(decoded, 0, 0);
  } finally { decoded.close(); }
  const oriented = orientPixels(raw.ctx.getImageData(0, 0, raw.canvas.width, raw.canvas.height), jpeg.orientation);
  raw.canvas.width = oriented.width; raw.canvas.height = oriented.height;
  raw.ctx.putImageData(new ImageData(oriented.data, oriented.width, oriented.height), 0, 0);
  const gain = raw.canvas;
  try {
    // The editing copy carries the same orientation as the SDR export. The map's
    // embedded EXIF, if present, is applied by the browser decoder too.
    const base = await createImageBitmap(preview);
    try {
      if (Math.abs(gain.width / gain.height - base.width / base.height) > .05) throw new UnsupportedHDRInput('The JPEG gain map has a different orientation. Use the optional Mac helper.');
      const { canvas, ctx } = surface(gain.width, gain.height);
      ctx.drawImage(base, 0, 0, canvas.width, canvas.height);
      const sdr = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      ctx.drawImage(gain, 0, 0);
      const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height);
      for (let p = 0; p < pixels.data.length; p += 4) {
        const value = Math.round(255 * normalizeGainRGB(
          [pixels.data[p] / 255, pixels.data[p + 1] / 255, pixels.data[p + 2] / 255],
          jpeg.metadata,
          [SRGB_LINEAR[sdr[p]], SRGB_LINEAR[sdr[p + 1]], SRGB_LINEAR[sdr[p + 2]]],
        ));
        pixels.data[p] = pixels.data[p + 1] = pixels.data[p + 2] = value;
        pixels.data[p + 3] = 255;
      }
      ctx.putImageData(pixels, 0, 0);
      return canvas;
    } finally { base.close(); }
  } finally { gain.width = gain.height = 1; }
}
