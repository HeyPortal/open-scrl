import { afterEach, expect, it, vi } from 'vitest';
import { editingPhoto } from './decodePhoto';
import { hdrCapabilities, renderNativeHDRSlide } from '@/export/nativeHDR';
import { newDocument } from '@/editor/documentStore';

vi.mock('heic2any', () => ({ default: vi.fn(async () => new Blob(['editing copy'], { type: 'image/jpeg' })) }));
afterEach(() => { vi.unstubAllEnvs(); vi.unstubAllGlobals(); vi.restoreAllMocks(); });
it('never uploads an original or probes the native helper in production', async () => {
  vi.stubEnv('DEV', false);
  vi.stubGlobal('createImageBitmap', vi.fn().mockRejectedValue(new Error('Unsupported image')));
  const fetch = vi.spyOn(globalThis, 'fetch');
  expect((await editingPhoto(new File(['original'], 'photo.heic'))).type).toBe('image/jpeg');
  expect(await hdrCapabilities()).toEqual({ hdr: false });
  await expect(renderNativeHDRSlide(newDocument(), 0)).rejects.toThrow(/only in bun run dev/);
  expect(fetch).not.toHaveBeenCalled();
});
