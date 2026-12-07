import { afterEach, describe, expect, it, vi } from 'vitest';
import { newDocument } from '@/editor/documentStore';
import { createHeifSession, hdrCapabilities, renderHDRSlide } from './hdr';
import { hasHDR, peakGain, renderBrowserHDRSlide, rescaleGain } from './browserHDR';
import { outputMetadata, rgb } from './gainmap/metadata';
import * as interFonts from '@/render/fonts/inter';
import * as familyFonts from '@/render/fonts/families';

vi.mock('./video', () => ({ inspectSlideVideo: vi.fn(async () => ({ animated: false })) }));
const canvas = {
  width: 0, height: 0,
  getContext: () => ({
    scale: vi.fn(), fillRect: vi.fn(), clearRect: vi.fn(), save: vi.fn(), restore: vi.fn(),
    translate: vi.fn(), rotate: vi.fn(), setTransform: vi.fn(), drawImage: vi.fn(),
    fillText: vi.fn(), measureText: vi.fn(() => ({ width: 10 })),
    fillStyle: '', font: '', textBaseline: '', textAlign: '', globalAlpha: 1, globalCompositeOperation: 'source-over',
  }),
};
afterEach(() => { vi.restoreAllMocks(); vi.unstubAllGlobals(); });
describe('browser HDR safeguards', () => {
  it('reports support without asking for a development helper', async () => {
    vi.stubGlobal('createImageBitmap', vi.fn()); vi.stubGlobal('Worker', vi.fn());
    const fetch = vi.spyOn(globalThis, 'fetch');
    expect((await hdrCapabilities()).hdr).toBe(true); expect(fetch).not.toHaveBeenCalled();
    vi.unstubAllGlobals();
  });
  it('rejects an SDR-only slide without rendering an SDR substitute', async () => {
    vi.spyOn(document, 'createElement').mockReturnValue(canvas as unknown as HTMLCanvasElement);
    const doc = newDocument({ name: 'Small', width: 10, height: 10 });
    await expect(renderBrowserHDRSlide(doc, 0, 1)).rejects.toThrow(/no visible HDR.*No SDR substitution/);
  });
  it('rejects oversized slides and already cancelled requests', async () => {
    const doc = newDocument({ name: 'Large', width: 5000, height: 5000 });
    await expect(renderHDRSlide(doc, 0)).rejects.toThrow(/24 megapixel/);
    const controller = new AbortController(); controller.abort();
    await expect(renderHDRSlide(doc, 0, 1, controller.signal)).rejects.toMatchObject({ name: 'AbortError' });
  });
  it('rejects animation before rendering', async () => {
    const { inspectSlideVideo } = await import('./video');
    vi.mocked(inspectSlideVideo).mockResolvedValueOnce({ animated: true, width: 10, height: 10, duration: 1, assets: [] } as unknown as Awaited<ReturnType<typeof inspectSlideVideo>>);
    await expect(renderHDRSlide(newDocument(), 0)).rejects.toThrow(/video or animated GIFs/);
  });
  it('rejects all-black maps, black SDR pixels, 1-LSB ringing, zero gainMapMax and isolated pixels', () => {
    const rgba = (n: number) => new Uint8ClampedArray([n, n, n, 255]);
    expect(hasHDR(rgba(0), rgba(255))).toBe(false);
    expect(hasHDR(rgba(255), rgba(0))).toBe(false);
    expect(hasHDR(rgba(64), rgba(255))).toBe(true);
    // 1-LSB ringing over white must not pass, even at 8 stops or 2 stops.
    expect(hasHDR(rgba(1), rgba(255), outputMetadata)).toBe(false);
    expect(hasHDR(rgba(1), rgba(255), { ...outputMetadata, gainMapMax: rgb(2), hdrCapacityMax: 2 })).toBe(false);
    // All-zero gainMapMax must fail even with a full-white gain map.
    expect(hasHDR(rgba(255), rgba(255), { ...outputMetadata, gainMapMax: rgb(0), hdrCapacityMax: 1 })).toBe(false);
    // A single stray pixel on a 100x100 canvas must not pass the area threshold.
    const count = 100 * 100;
    const gain = new Uint8ClampedArray(count * 4);
    const sdr = new Uint8ClampedArray(count * 4).fill(255);
    gain[0] = gain[1] = gain[2] = 255; gain[3] = 255;
    expect(hasHDR(gain, sdr, { ...outputMetadata, gainMapMax: rgb(2), hdrCapacityMax: 2 })).toBe(false);
    // A genuine highlight patch (10 pixels) passes.
    for (let i = 0; i < 10; i++) { gain[i * 4] = gain[i * 4 + 1] = gain[i * 4 + 2] = 255; gain[i * 4 + 3] = 255; }
    expect(hasHDR(gain, sdr, { ...outputMetadata, gainMapMax: rgb(2), hdrCapacityMax: 2 })).toBe(true);
  });
  it('derives peak gain from a high percentile and rescales RGB maps to grayscale [0, peak]', () => {
    const count = 1000;
    const gain = new Uint8ClampedArray(count * 4);
    const sdr = new Uint8ClampedArray(count * 4);
    // 997 pixels at ~2 stops (byte 64) over white, plus 3 isolated 8-stop spikes (byte 255).
    for (let i = 0; i < count; i++) {
      const p = i * 4;
      const g = i < 3 ? 255 : 64;
      gain[p] = g; gain[p + 1] = g; gain[p + 2] = g; gain[p + 3] = 255;
      sdr[p] = sdr[p + 1] = sdr[p + 2] = 221; sdr[p + 3] = 255;
    }
    const peak = peakGain(gain, sdr);
    expect(peak).toBeCloseTo(64 / 255 * 8, 4);
    // Distinct RGB pixel collapses to grayscale and rescales [0, peak] onto [0, 255].
    const mixed = new Uint8ClampedArray([64, 0, 0, 255, 64, 64, 64, 255, 32, 32, 32, 255]);
    rescaleGain(mixed, peak);
    expect(mixed[0]).toBe(mixed[1]); expect(mixed[1]).toBe(mixed[2]);
    expect(mixed[4]).toBe(255); expect(mixed[5]).toBe(255); expect(mixed[6]).toBe(255);
    expect(mixed[8]).toBeCloseTo(128, -1);
  });
  it('awaits Inter and custom layer fonts before painting HDR overlay masks', async () => {
    vi.spyOn(document, 'createElement').mockReturnValue(canvas as unknown as HTMLCanvasElement);
    const loadInter = vi.spyOn(interFonts, 'loadInterFonts').mockResolvedValue();
    const ensureFonts = vi.spyOn(familyFonts, 'ensureLayerFonts').mockResolvedValue();
    const doc = newDocument({ name: 'Fonts', width: 100, height: 100 });
    const sid = doc.slideOrder[0];
    doc.layers.t1 = {
      id: 't1', kind: 'text', name: 'Title', x: 0, y: 0, width: 80, height: 30, rotation: 0, opacity: 1,
      visible: true, locked: false, text: 'Hello', fontFamily: 'Inter', fontSize: 16, fontWeight: 600,
      italic: false, fill: '#fff', align: 'left', lineHeight: 1.2, letterSpacing: 0,
    };
    doc.slides[sid].layerOrder = ['t1'];
    await expect(renderBrowserHDRSlide(doc, 0, 1)).rejects.toThrow(/no visible HDR/);
    expect(loadInter).toHaveBeenCalledOnce();
    expect(ensureFonts).toHaveBeenCalledOnce();
  });
  it('reuses one HEIC worker across decodes and terminates it on dispose and abort', async () => {
    let created = 0, terminated = 0, hold = false;
    class FakeWorker {
      onmessage: ((e: MessageEvent) => void) | null = null;
      onerror: ((e: ErrorEvent) => void) | null = null;
      onmessageerror: (() => void) | null = null;
      postMessage = vi.fn(() => { if (!hold) queueMicrotask(() => this.onmessage?.({ data: { result: null } } as MessageEvent)); });
      terminate = vi.fn(() => { terminated++; });
      constructor() { created++; }
    }
    vi.stubGlobal('Worker', FakeWorker);
    const session = createHeifSession();
    expect(await session.decode(new ArrayBuffer(8))).toBeNull();
    expect(await session.decode(new ArrayBuffer(8))).toBeNull();
    expect(created).toBe(1);
    expect(terminated).toBe(0);
    session.dispose();
    expect(terminated).toBe(1);

    // Aborting during a pending decode terminates the worker immediately.
    hold = true;
    const hanging = createHeifSession();
    const controller = new AbortController();
    const pending = hanging.decode(new ArrayBuffer(8), controller.signal);
    controller.abort();
    await expect(pending).rejects.toMatchObject({ name: 'AbortError' });
    expect(terminated).toBe(2);
  });
});
