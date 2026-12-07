import { encodeJPEGMetadata } from '@monogrid/gainmap-js/libultrahdr';
import type { Page } from './test';

/** Small, deterministic actual JPEGs; no camera files or external assets. */
export async function hdrPhoto(page: Page) {
  const data = await page.evaluate(async () => {
    const canvas = document.createElement('canvas'); canvas.width = canvas.height = 64;
    const ctx = canvas.getContext('2d')!;
    const jpeg = () => new Promise<number[]>(resolve => canvas.toBlob(async b => resolve([...new Uint8Array(await b!.arrayBuffer())]), 'image/jpeg', 1));
    ctx.fillStyle = '#ddd'; ctx.fillRect(0, 0, 64, 64); const base = await jpeg();
    ctx.fillStyle = '#000'; ctx.fillRect(0, 0, 64, 64);
    ctx.fillStyle = '#fff'; ctx.fillRect(32, 0, 32, 64); const gain = await jpeg();
    return { base, gain };
  });
  return Buffer.from(encodeJPEGMetadata({
    gainMapMin: [0, 0, 0], gainMapMax: [2, 2, 2], gamma: [1, 1, 1], offsetSdr: [0, 0, 0], offsetHdr: [0, 0, 0], hdrCapacityMin: 0, hdrCapacityMax: 2,
    sdr: { data: new Uint8Array(data.base), mimeType: 'image/jpeg', width: 64, height: 64 },
    gainMap: { data: new Uint8Array(data.gain), mimeType: 'image/jpeg', width: 64, height: 64 },
  }));
}
