// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { newDocument } from '@/editor/documentStore';
import { NoVisibleHDRError } from '@/export/gainmap/metadata';
const mocks = vi.hoisted(() => ({ createZip: vi.fn(), download: vi.fn(), render: vi.fn(), inspect: vi.fn(), video: vi.fn(), renderHDR: vi.fn(), disposeHeif: vi.fn(), createHeif: vi.fn() }));
vi.mock('@/export/ExportController', () => ({ createNamedBlobZip: mocks.createZip, downloadBlob: mocks.download, renderProjectSlides: mocks.render, zipBlobs: vi.fn() }));
vi.mock('@/export/video', () => ({ inspectSlideVideo: mocks.inspect, renderSlideAsVideoResource: mocks.video }));
vi.mock('@/export/hdr', async (actual) => ({ ...(await actual<typeof import('@/export/hdr')>()), renderHDRSlide: mocks.renderHDR, createHeifSession: mocks.createHeif }));
import { exportInstagramCarousel, exportSlide } from './export';

function threeSlideDoc() {
  const doc = newDocument({ name: 'Portrait', width: 1080, height: 1350 });
  doc.name = 'Trip';
  doc.slideOrder = ['s1', 's2', 's3'];
  doc.slides = {
    s1: { id: 's1', layerOrder: [], background: { kind: 'solid', color: '#fff' } },
    s2: { id: 's2', layerOrder: [], background: { kind: 'solid', color: '#fff' } },
    s3: { id: 's3', layerOrder: [], background: { kind: 'solid', color: '#fff' } },
  };
  return doc;
}

beforeEach(() => {
  vi.resetAllMocks();
  mocks.createHeif.mockReturnValue({ decode: vi.fn(), dispose: mocks.disposeHeif });
});
describe('cancelled export resource ownership', () => {
  it('releases a completed ZIP without downloading if cancellation arrives during packaging', async () => {
    const controller = new AbortController();
    const release = vi.fn();
    const archive = { add: vi.fn(), discard: vi.fn(), close: vi.fn(async () => {
      controller.abort();
      return { blob: new Blob(['zip']), release };
    }) };
    mocks.createZip.mockResolvedValue(archive);
    mocks.render.mockResolvedValue([new Blob(['image'])]);
    await expect(exportInstagramCarousel(newDocument(), undefined, { animation: 'still', signal: controller.signal })).rejects.toMatchObject({ name: 'AbortError' });
    expect(release).toHaveBeenCalledOnce();
    expect(mocks.download).not.toHaveBeenCalled();
  });

  it('releases a completed video without downloading if it was cancelled before delivery', async () => {
    const controller = new AbortController();
    const release = vi.fn();
    mocks.inspect.mockResolvedValue({ animated: true });
    mocks.video.mockImplementation(async () => {
      controller.abort();
      return { blob: new Blob(['video']), release };
    });
    await expect(exportSlide(newDocument(), 0, { animation: 'auto', signal: controller.signal })).rejects.toMatchObject({ name: 'AbortError' });
    expect(release).toHaveBeenCalledOnce();
    expect(mocks.download).not.toHaveBeenCalled();
  });
});

describe('mixed HDR carousel export', () => {
  it('exports HDR stills with _HDR suffix, SDR stills as standard JPEG and animated slides as MP4', async () => {
    const added: string[] = [];
    const archive = {
      add: vi.fn(async (name: string) => { added.push(name); }),
      discard: vi.fn(),
      close: vi.fn(async () => ({ blob: new Blob(['zip']), release: vi.fn() })),
    };
    mocks.createZip.mockResolvedValue(archive);
    mocks.inspect.mockImplementation(async (_doc, sid) => ({ animated: sid === 's3' }));
    mocks.renderHDR.mockImplementation(async (_doc, index) => {
      if (index === 0) return new Blob(['hdr'], { type: 'image/jpeg' });
      throw new NoVisibleHDRError();
    });
    mocks.render.mockResolvedValue([new Blob(['sdr'], { type: 'image/jpeg' })]);
    mocks.video.mockResolvedValue({ blob: new Blob(['mp4']), release: vi.fn() });

    const result = await exportInstagramCarousel(threeSlideDoc(), undefined, { format: 'hdr', quality: .88, pixelRatio: 2, animation: 'auto' });

    expect(added).toEqual(['01_HDR.jpg', '02.jpg', '03.mp4']);
    expect(result.hdrReport).toEqual({ hdrSlides: [0], sdrSlides: [1], videoSlides: [2] });
    expect(mocks.render).toHaveBeenCalledWith(expect.anything(), [1], expect.objectContaining({ format: 'jpeg', quality: .88, pixelRatio: 2 }));
    expect(mocks.createHeif).toHaveBeenCalledOnce();
    expect(mocks.disposeHeif).toHaveBeenCalledOnce();
  });

  it('exports animated slides as standard JPEG when user chooses still animation', async () => {
    const added: string[] = [];
    const archive = {
      add: vi.fn(async (name: string) => { added.push(name); }),
      discard: vi.fn(),
      close: vi.fn(async () => ({ blob: new Blob(['zip']), release: vi.fn() })),
    };
    mocks.createZip.mockResolvedValue(archive);
    mocks.inspect.mockImplementation(async (_doc, sid) => ({ animated: sid === 's3' }));
    mocks.renderHDR.mockImplementation(async (_doc, index) => {
      if (index === 0) return new Blob(['hdr'], { type: 'image/jpeg' });
      throw new NoVisibleHDRError();
    });
    mocks.render.mockResolvedValue([new Blob(['sdr'], { type: 'image/jpeg' })]);

    const result = await exportInstagramCarousel(threeSlideDoc(), undefined, { format: 'hdr', quality: .9, pixelRatio: 1, animation: 'still' });

    expect(added).toEqual(['01_HDR.jpg', '02.jpg', '03.jpg']);
    expect(result.files.map(f => f.name)).toEqual(['Trip_01_HDR.jpg', 'Trip_02.jpg', 'Trip_03.jpg']);
    expect(result.hdrReport).toEqual({ hdrSlides: [0], sdrSlides: [1, 2], videoSlides: [] });
    expect(mocks.video).not.toHaveBeenCalled();
  });

  it('fails if zero selected still slides have HDR and never downloads a ZIP', async () => {
    const archive = { add: vi.fn(), discard: vi.fn(), close: vi.fn() };
    mocks.createZip.mockResolvedValue(archive);
    mocks.inspect.mockResolvedValue({ animated: false });
    mocks.renderHDR.mockRejectedValue(new NoVisibleHDRError());
    mocks.render.mockResolvedValue([new Blob(['sdr'], { type: 'image/jpeg' })]);

    await expect(exportInstagramCarousel(threeSlideDoc(), undefined, { format: 'hdr' })).rejects.toThrow(/No selected slides have visible HDR/);
    expect(archive.discard).toHaveBeenCalledOnce();
    expect(mocks.download).not.toHaveBeenCalled();
    expect(mocks.disposeHeif).toHaveBeenCalledOnce();
  });

  it('aborts the carousel if an HDR slide fails validation or encoding', async () => {
    const archive = { add: vi.fn(), discard: vi.fn(), close: vi.fn() };
    mocks.createZip.mockResolvedValue(archive);
    mocks.inspect.mockResolvedValue({ animated: false });
    mocks.renderHDR.mockRejectedValue(new Error('HDR validation failed. No SDR substitution was made.'));

    await expect(exportInstagramCarousel(threeSlideDoc(), undefined, { format: 'hdr' })).rejects.toThrow(/HDR validation failed/);
    expect(archive.discard).toHaveBeenCalledOnce();
    expect(mocks.disposeHeif).toHaveBeenCalledOnce();
  });

  it('still rejects single-slide HDR export of an SDR-only slide', async () => {
    mocks.renderHDR.mockRejectedValue(new NoVisibleHDRError());
    await expect(exportSlide(newDocument(), 0, { format: 'hdr' })).rejects.toThrow(/no visible HDR/);
  });
});
