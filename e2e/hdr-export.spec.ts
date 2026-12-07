import { readFile } from 'node:fs/promises';
import { BlobReader, BlobWriter, ZipReader } from '@zip.js/zip.js';
import { expect, test } from './fixtures/test';
import { hdrPhoto } from './fixtures/hdrPhoto';
import { parseGainJPEG } from '../src/export/gainmap/jpeg';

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

test('mixed HDR and text-slide carousel exports HDR and standard JPEGs with report', async ({ page }) => {
  await page.goto('/');
  const original = await hdrPhoto(page);
  await page.getByRole('button', { name: 'Create carousel', exact: true }).click();
  await page.getByLabel('Import media files').setInputFiles({ name: 'highlights.jpg', mimeType: 'image/jpeg', buffer: original });
  await page.getByAltText('highlights.jpg').click();
  await page.evaluate(async () => {
    const storePath = '/src/editor/documentStore.ts';
    const { useDocumentStore } = await import(storePath) as typeof import('../src/editor/documentStore');
    useDocumentStore.setState((state) => {
      const doc = structuredClone(state.doc);
      doc.format = { name: 'Small', width: 120, height: 120 };
      const first = doc.slideOrder[0];
      const photo = Object.values(doc.layers).find(l => l.kind === 'image')!;
      if (photo.kind !== 'image') throw new Error('Missing fixture photo');
      doc.layers[photo.id] = { ...photo, x: 0, y: 0, width: 120, height: 120, rotation: 0, opacity: 1, cornerRadius: 0, cropScale: 1, cropOffsetX: 0, cropOffsetY: 0, strokeWidth: 0, shadow: null };
      doc.slides[first].layerOrder = [photo.id];
      doc.slideOrder.push('slide-text');
      doc.slides['slide-text'] = { id: 'slide-text', layerOrder: ['title'], background: { kind: 'solid', color: '#111111' } };
      doc.layers.title = {
        id: 'title', kind: 'text', name: 'Title', x: 10, y: 40, width: 100, height: 40, rotation: 0, opacity: 1,
        visible: true, locked: false, text: 'SDR caption', fontFamily: 'Inter', fontSize: 18, fontWeight: 600,
        italic: false, fill: '#ffffff', align: 'center', lineHeight: 1.2, letterSpacing: 0,
      };
      return { ...state, doc };
    });
  });
  await page.getByRole('button', { name: 'Export Carousel', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Export', exact: true });
  await expect(dialog).toBeVisible();
  const downloadPromise = page.waitForEvent('download');
  const report = await page.evaluate(async () => {
    const exportPath = '/src/editor/exportStore.ts';
    const { useExport } = await import(exportPath) as typeof import('../src/editor/exportStore');
    await useExport.getState().exportCarousel({ format: 'hdr', quality: .9, pixelRatio: 1, animation: 'auto' });
    return {
      outcome: useExport.getState().outcome,
      error: useExport.getState().error,
      lastHDRReport: useExport.getState().lastHDRReport,
      lastFiles: useExport.getState().lastFiles.map(f => f.name),
    };
  });
  const download = await downloadPromise;
  expect(await download.failure()).toBeNull();
  expect(download.suggestedFilename()).toMatch(/_HDR_instagram\.zip$/);
  expect(report.outcome).toBe('complete');
  expect(report.error).toBeNull();
  expect(report.lastHDRReport).toEqual({ hdrSlides: [0], sdrSlides: [1], videoSlides: [] });
  await expect(dialog.getByText('HDR: slide 1 · Standard: slide 2', { exact: true })).toBeVisible();
  expect(report.lastFiles).toEqual([expect.stringMatching(/_01_HDR\.jpg$/), expect.stringMatching(/_02\.jpg$/)]);

  const zipBytes = await readFile((await download.path())!);
  const reader = new ZipReader(new BlobReader(new Blob([new Uint8Array(zipBytes)])));
  try {
    const entries = await reader.getEntries();
    expect(entries.map(e => e.filename)).toEqual(['01_HDR.jpg', '02.jpg']);
    const hdrEntry = entries[0], sdrEntry = entries[1];
    if (hdrEntry.directory || sdrEntry.directory) throw new Error('Expected files');
    const hdrBytes = new Uint8Array(await (await hdrEntry.getData(new BlobWriter())).arrayBuffer());
    const sdrBytes = new Uint8Array(await (await sdrEntry.getData(new BlobWriter())).arrayBuffer());
    const parsedHdr = parseGainJPEG(hdrBytes, { strict: true });
    expect(parsedHdr).not.toBeNull();
    expect(parsedHdr!.metadata.gainMapMax[0]).toBeCloseTo(1.98, 1);
    expect([...sdrBytes.slice(0, 2)]).toEqual([0xff, 0xd8]);
    expect(parseGainJPEG(sdrBytes)).toBeNull();
  } finally { await reader.close(); }
});
