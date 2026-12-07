import { expect, test } from './fixtures/test';
import { hdrPhoto } from './fixtures/hdrPhoto';

test('HDR maps follow photo geometry, slide seams, background dimming and overlay alpha', async ({ page }) => {
  await page.goto('/');
  const original = await hdrPhoto(page);
  await page.getByRole('button', { name: 'Create carousel', exact: true }).click();
  await page.getByLabel('Import media files').setInputFiles({ name: 'highlights.jpg', mimeType: 'image/jpeg', buffer: original });
  await page.getByAltText('highlights.jpg').click();
  const result = await page.evaluate(async () => {
    const storePath = '/src/editor/documentStore.ts', hdrPath = '/src/export/hdr.ts', jpegPath = '/src/export/gainmap/jpeg.ts';
    const { useDocumentStore } = await import(storePath) as typeof import('../src/editor/documentStore');
    const { renderHDRSlide } = await import(hdrPath) as typeof import('../src/export/hdr');
    const { parseGainJPEG } = await import(jpegPath) as typeof import('../src/export/gainmap/jpeg');
    const doc = structuredClone(useDocumentStore.getState().doc);
    doc.format = { name: 'Small', width: 100, height: 100 };
    const sid = doc.slideOrder[0];
    const original = Object.values(doc.layers).find(l => l.kind === 'image')!;
    if (original.kind !== 'image') throw new Error('Missing fixture photo');
    const photo = { ...original, x: 0, y: 0, width: 100, height: 100, rotation: 0, opacity: 1, cornerRadius: 0, cropScale: 1, cropOffsetX: 0, cropOffsetY: 0, strokeWidth: 0, shadow: null };
    doc.layers = { photo: { ...photo, id: 'photo' } }; doc.slides[sid].layerOrder = ['photo'];
    const samples = async (index: number, points: [number, number][]) => {
      const blob = await renderHDRSlide(doc, index);
      const parsed = parseGainJPEG(new Uint8Array(await blob.arrayBuffer()))!;
      const map = await createImageBitmap(new Blob([parsed.gain]), { colorSpaceConversion: 'none' });
      const c = document.createElement('canvas'); c.width = c.height = 100; const ctx = c.getContext('2d')!; ctx.drawImage(map, 0, 0); map.close();
      const maxStops = parsed.metadata.gainMapMax[0];
      return {
        maxStops,
        stops: points.map(([x, y]) => ctx.getImageData(x, y, 1, 1).data[0] / 255 * maxStops),
      };
    };
    doc.layers.overlay = { id: 'overlay', kind: 'shape', name: 'Overlay', x: 50, y: 0, width: 50, height: 50, rotation: 0, opacity: .5, visible: true, locked: false, shape: 'rect', cornerRadius: 0, fill: '#000', stroke: '#000', strokeWidth: 0 };
    doc.slides[sid].layerOrder.push('overlay');
    const alpha = await samples(0, [[25, 25], [75, 25], [75, 75]]);
    doc.layers.overlay.width = doc.layers.overlay.height = 100; doc.layers.overlay.x = 0; doc.layers.overlay.opacity = 1;
    let covered = '';
    try { await renderHDRSlide(doc, 0); } catch (e) { covered = (e as Error).message; }
    doc.slides[sid].layerOrder = ['photo'];
    doc.layers.photo = { ...photo, id: 'photo', mask: 'ellipse', rotation: 30, cropScale: 2, cropOffsetX: .5, stroke: '#fff', strokeWidth: 10 };
    const mask = await samples(0, [[0, 0], [50, 50], [50, 2]]);
    doc.layers = {}; doc.slides[sid].layerOrder = [];
    doc.slides[sid].background = { kind: 'image', assetId: photo.assetId, color: '#fff', blur: 2, dim: .1 };
    const background = await samples(0, [[25, 50], [75, 50]]);
    doc.slides[sid].background = { kind: 'solid', color: '#fff' };
    doc.layers = { photo: { ...photo, id: 'photo', x: 80, width: 40 } }; doc.slides[sid].layerOrder = ['photo'];
    doc.slideOrder.push('next'); doc.slides.next = { id: 'next', layerOrder: [], background: { kind: 'solid', color: '#fff' } };
    const seam = await samples(1, [[10, 50], [30, 50]]);
    return { alpha, covered, mask, background, seam };
  });
  expect(result.alpha.maxStops).toBeCloseTo(1.98, 1);
  expect(result.alpha.stops[0]).toBeLessThan(0.1);
  expect(result.alpha.stops[1]).toBeCloseTo(1.0, 1);
  expect(result.alpha.stops[2]).toBeCloseTo(1.98, 1);
  expect(result.covered).toMatch(/no visible HDR.*No SDR substitution/);
  expect(result.mask.stops[0]).toBeLessThan(0.1);
  expect(result.mask.stops[1]).toBeGreaterThan(1.8);
  expect(result.mask.stops[2]).toBeLessThan(0.1);
  expect(result.background.maxStops).toBeCloseTo(1.78, 1);
  expect(result.background.stops[0]).toBeLessThan(0.1);
  expect(result.background.stops[1]).toBeCloseTo(1.78, 1);
  expect(result.seam.stops[0]).toBeGreaterThan(1.8);
  expect(result.seam.stops[1]).toBeLessThan(0.1);
});
