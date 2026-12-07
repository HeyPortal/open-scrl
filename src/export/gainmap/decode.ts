import { orientPixels } from './orientation';
import { linear, normalizeGain, UnsupportedHDRInput } from './metadata';
import { parseGainJPEG } from './jpeg';
import type { GainPixels } from './heif';

export function surface(width: number, height: number) {
  const canvas = document.createElement('canvas'); canvas.width = width; canvas.height = height;
  const ctx = canvas.getContext('2d', { willReadFrequently: true });
  if (!ctx) throw new Error('Canvas unavailable.');
  return { canvas, ctx };
}
/** HEIC decoding owns its worker so cancellation also frees the WASM heap. */
async function heif(bytes: ArrayBuffer, signal?: AbortSignal): Promise<GainPixels | null> {
  const worker = new Worker(new URL('./heif.worker.ts', import.meta.url), { type: 'module' });
  return new Promise((resolve, reject) => {
    const finish = () => { worker.terminate(); signal?.removeEventListener('abort', abort); };
    const abort = () => { finish(); reject(new DOMException('Export cancelled.', 'AbortError')); };
    if (signal?.aborted) { abort(); return; }
    signal?.addEventListener('abort', abort, { once: true });
    worker.onerror = (event) => { event.preventDefault(); finish(); reject(new Error(event.message || 'HEIC decoder failed.')); };
    worker.onmessageerror = () => { finish(); reject(new Error('Could not read the HEIC decoder response.')); };
    worker.onmessage = (event: MessageEvent<{ result?: GainPixels | null; error?: string; unsupported?: boolean }>) => {
      finish();
      if (event.data.error) reject(event.data.unsupported ? new UnsupportedHDRInput(event.data.error) : new Error(event.data.error));
      else resolve(event.data.result ?? null);
    };
    worker.postMessage(bytes, [bytes]);
  });
}
export async function decodeGainMap(source: Blob, preview: Blob, signal?: AbortSignal): Promise<HTMLCanvasElement | null> {
  const bytes = new Uint8Array(await source.arrayBuffer());
  const container = new TextDecoder().decode(bytes.subarray(4, 12));
  if (container.startsWith('ftyp')) {
    const result = await heif(bytes.buffer, signal);
    if (!result) return null;
    const { canvas, ctx } = surface(result.width, result.height);
    ctx.putImageData(new ImageData(result.data, result.width, result.height), 0, 0);
    return canvas;
  }
  const jpeg = parseGainJPEG(bytes);
  if (!jpeg) return null;
  const decoded = await createImageBitmap(new Blob([jpeg.gain]), { colorSpaceConversion: 'none' });
  const raw = surface(decoded.width, decoded.height);
  raw.ctx.drawImage(decoded, 0, 0); decoded.close();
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
        for (let c = 0; c < 3; c++) pixels.data[p + c] = 255 * normalizeGain(pixels.data[p + c] / 255, c, jpeg.metadata, linear(sdr[p + c] / 255));
        pixels.data[p + 3] = 255;
      }
      ctx.putImageData(pixels, 0, 0);
      return canvas;
    } finally { base.close(); }
  } finally { gain.width = gain.height = 1; }
}
