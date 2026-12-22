import { expect, test } from './fixtures/test';
import type { Page } from '@playwright/test';

async function openWithVideo(page: Page) {
  await page.goto('/');
  await page.getByRole('button', { name: /create|start/i }).first().click();
  const added = await page.evaluate(async () => {
    const path = '/e2e/fixtures/trimVideo.ts';
    return (await import(path) as typeof import('./fixtures/trimVideo')).addTrimVideo();
  });
  test.skip(added === null, 'This Chromium build has no H.264 encoder');
  return added!.layerId;
}

const trimOf = (page: Page, layerId: string) => page.evaluate(async (id) => {
  const path = '/src/editor/documentStore.ts';
  const layer = (await import(path) as typeof import('../src/editor/documentStore')).useDocumentStore.getState().doc.layers[id];
  return layer.kind === 'image' ? layer.trim ?? null : null;
}, layerId);

test('trims a video by dragging, typing and keyboard, as one undoable edit', async ({ page }) => {
  const layerId = await openWithVideo(page);
  await page.getByRole('button', { name: 'Trim video…' }).first().click();
  const dialog = page.getByRole('dialog', { name: 'Trim video' });
  const start = dialog.getByRole('slider', { name: 'Clip start' }), end = dialog.getByRole('slider', { name: 'Clip end' });
  await expect(end).toHaveAttribute('aria-valuetext', '0:12.0');

  // Drag the end handle back a quarter of the way, then type exact points.
  const rail = (await dialog.locator('.trim-rail').boundingBox())!, grip = (await end.boundingBox())!;
  await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2);
  await page.mouse.down();
  await page.mouse.move(grip.x + grip.width / 2 - rail.width / 4, grip.y + grip.height / 2, { steps: 4 });
  await page.mouse.up();
  await expect.poll(async () => Number(await end.getAttribute('aria-valuenow'))).toBeCloseTo(9, 0);

  await dialog.getByLabel('Start', { exact: true }).fill('0:04');
  await dialog.getByLabel('Start', { exact: true }).press('Enter');
  await dialog.getByLabel('Length', { exact: true }).fill('4');
  await dialog.getByLabel('Length', { exact: true }).press('Enter');
  await expect(end).toHaveAttribute('aria-valuetext', '0:08.0');
  await start.focus();
  await page.keyboard.press('Shift+ArrowRight');
  await expect(start).toHaveAttribute('aria-valuetext', '0:05.0');
  await expect(dialog.getByRole('status')).toContainText('3-second video');

  // Sliding the clip keeps its length.
  const clip = dialog.getByRole('slider', { name: 'Clip position' });
  await clip.focus();
  await page.keyboard.press('ArrowRight');
  await expect(end).toHaveAttribute('aria-valuetext', '0:08.1');
  await page.keyboard.press('ArrowLeft');

  // The preview stays inside the clip.
  await dialog.getByRole('button', { name: 'Play clip' }).click();
  const seen = await page.evaluate(() => new Promise<number[]>((resolve) => {
    const video = document.querySelector<HTMLVideoElement>('.trim-stage video')!, times: number[] = [];
    video.currentTime = 7.6;
    const started = performance.now();
    const sample = () => { if (!video.seeking) times.push(video.currentTime); if (performance.now() - started > 1500) resolve(times); else requestAnimationFrame(sample); };
    requestAnimationFrame(sample);
  }));
  expect(Math.min(...seen)).toBeGreaterThanOrEqual(4.9);
  expect(Math.max(...seen)).toBeLessThan(8.2);
  expect(seen.at(-1)).toBeLessThan(7.5);

  expect(await trimOf(page, layerId)).toBeNull();
  await dialog.getByRole('button', { name: 'Done' }).click();
  // The dialog hides before its close event ends the overlay, and shortcuts are off until then.
  await expect(page.locator('.trim-dialog')).toHaveCount(0);
  expect(await trimOf(page, layerId)).toEqual({ start: 5, end: 8 });
  await expect(page.getByText(/Plays 0:05.0 – 0:08.0/)).toBeVisible();

  await page.keyboard.press('ControlOrMeta+z');
  await expect.poll(() => trimOf(page, layerId)).toBeNull();
  await page.keyboard.press('ControlOrMeta+Shift+z');
  await expect.poll(() => trimOf(page, layerId)).toEqual({ start: 5, end: 8 });
});

test('closing the trimmer without finishing leaves the video alone, and shortcuts stay off while it is open', async ({ page }) => {
  const layerId = await openWithVideo(page);
  await page.getByRole('button', { name: 'Trim video…' }).first().click();
  const dialog = page.getByRole('dialog', { name: 'Trim video' });
  const start = dialog.getByRole('slider', { name: 'Clip start' });
  await expect(dialog.getByRole('slider', { name: 'Clip end' })).toHaveAttribute('aria-valuetext', '0:12.0');
  await start.focus();
  await page.keyboard.press('PageUp');
  await expect(start).toHaveAttribute('aria-valuetext', '0:01.0');
  await page.keyboard.press('Delete');
  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
  expect(await trimOf(page, layerId)).toBeNull();
});

test('slide thumbnails open on the first frame of the clip', async ({ page }) => {
  const layerId = await openWithVideo(page);
  await page.evaluate(async (id) => {
    const path = '/src/editor/documentStore.ts';
    const store = (await import(path) as typeof import('../src/editor/documentStore')).useDocumentStore.getState();
    store.updateLayer(id, { x: 0, y: 0, width: store.doc.format.width, height: store.doc.format.height });
    store.trimVideo(id, { start: 10, end: 12 });
  }, layerId);
  const corner = () => page.evaluate(async () => {
    const preview = '/src/render/preview.ts', store = '/src/editor/documentStore.ts', assets = '/src/store/assets.ts';
    const { paintSlidePreview, slideScene } = await import(preview) as typeof import('../src/render/preview');
    const { doc } = (await import(store) as typeof import('../src/editor/documentStore')).useDocumentStore.getState();
    const list = (await import(assets) as typeof import('../src/store/assets')).useAssets.getState().assets;
    const canvas = document.createElement('canvas'); canvas.width = 80; canvas.height = 100;
    const ctx = canvas.getContext('2d')!;
    await paintSlidePreview(ctx, slideScene(doc, doc.slideOrder[0]), doc.format, 80, new Map(list.map((asset) => [asset.id, asset])));
    return ctx.getImageData(4, 4, 1, 1).data[0];
  });
  // Second 10 is shade 200; the file's own first frame is shade 20.
  expect(Math.abs(await corner() - 200)).toBeLessThan(12);
});

test.describe('on a phone', () => {
  test.use({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true });

  test('opens from the selection menu and fits the screen', async ({ page }) => {
    const layerId = await openWithVideo(page);
    await page.getByRole('button', { name: 'More actions' }).tap();
    await page.getByRole('menuitem', { name: 'Trim video' }).tap();
    const dialog = page.getByRole('dialog', { name: 'Trim video' });
    await expect(dialog.getByRole('slider', { name: 'Clip end' })).toHaveAttribute('aria-valuetext', '0:12.0');
    const box = (await dialog.boundingBox())!;
    expect(box.x).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width).toBeLessThanOrEqual(390);
    expect(box.y + box.height).toBeLessThanOrEqual(844);
    await dialog.getByLabel('End', { exact: true }).fill('10');
    await dialog.getByLabel('End', { exact: true }).press('Enter');
    await dialog.getByRole('button', { name: 'Done' }).tap();
    expect(await trimOf(page, layerId)).toEqual({ start: 0, end: 10 });
  });
});

test.describe('on a phone turned sideways', () => {
  test.use({ viewport: { width: 844, height: 390 }, hasTouch: true, isMobile: true });

  test('keeps the preview clear of the timeline', async ({ page }) => {
    await openWithVideo(page);
    await page.getByRole('button', { name: 'More actions' }).tap();
    await page.getByRole('menuitem', { name: 'Trim video' }).tap();
    const dialog = page.getByRole('dialog', { name: 'Trim video' });
    const stage = (await dialog.locator('.trim-stage').boundingBox())!, controls = (await dialog.locator('.trim-controls').boundingBox())!;
    expect(stage.height).toBeGreaterThan(100);
    expect(stage.x + stage.width).toBeLessThanOrEqual(controls.x);
  });
});
