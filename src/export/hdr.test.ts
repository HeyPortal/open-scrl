import { afterEach, describe, expect, it, vi } from 'vitest';
import { newDocument } from '@/editor/documentStore';
import { hdrCapabilities, renderHDRSlide } from './hdr';
import { hasHDR, renderBrowserHDRSlide } from './browserHDR';

vi.mock('./video', () => ({ inspectSlideVideo: vi.fn(async () => ({ animated: false })) }));
const canvas = { width: 0, height: 0, getContext: () => ({ scale: vi.fn(), fillRect: vi.fn(), fillStyle: '' }) };
afterEach(() => vi.restoreAllMocks());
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
  it('rejects all-black maps, black SDR pixels and hidden gain', () => {
    const rgba = (n: number) => new Uint8ClampedArray([n, n, n, 255]);
    expect(hasHDR(rgba(0), rgba(255))).toBe(false);
    expect(hasHDR(rgba(255), rgba(0))).toBe(false);
    expect(hasHDR(rgba(64), rgba(255))).toBe(true);
  });
});
