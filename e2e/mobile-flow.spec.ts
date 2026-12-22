import { expect, test, type Page } from './fixtures/test';

const dockTab = (page: Page, name: string) => page.getByRole('tablist', { name: 'Editor tools' }).getByRole('tab', { name, exact: true });
const sheet = (page: Page, name: string) => page.getByRole('region', { name, exact: true });
const bar = (page: Page) => page.getByRole('toolbar', { name: 'Selection actions' });
const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true });

async function createCarousel(page: Page) {
  await page.goto('/');
  await button(page, 'Create carousel').tap();
  await expect(dockTab(page, 'Photos')).toBeVisible();
}

/** Two flat photos of different colours, small enough to import at once. */
async function pictures(page: Page) {
  const urls = await page.evaluate(() => ['#0f766e', '#f59e0b', '#1d4ed8'].map((colour) => {
    const canvas = document.createElement('canvas');
    canvas.width = 80; canvas.height = 100;
    const context = canvas.getContext('2d')!;
    context.fillStyle = colour; context.fillRect(0, 0, 80, 100);
    return canvas.toDataURL('image/png').split(',')[1];
  }));
  return urls.map((data, index) => ({ name: `${'abc'[index]}.png`, mimeType: 'image/png', buffer: Buffer.from(data, 'base64') }));
}

const layers = (page: Page) => page.evaluate(async () => {
  const path = '/src/editor/documentStore.ts';
  const { doc } = (await import(path)).useDocumentStore.getState();
  return doc.slides[doc.slideOrder[0]].layerOrder.map((id: string) => doc.layers[id]) as Array<{ x: number; y: number; text?: string; assetId?: string | null }>;
});

test.describe('phone workflows', () => {
  test.use({ viewport: { width: 390, height: 664 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });

  test('Back closes what is open, one step at a time, before it leaves the project', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Shapes').tap();
    await expect(sheet(page, 'Shapes')).toBeVisible();
    await page.goBack();
    await expect(sheet(page, 'Shapes')).toHaveCount(0);
    await expect(dockTab(page, 'Shapes')).toBeVisible();

    await dockTab(page, 'Shapes').tap();
    await button(page, 'Rectangle').tap();
    await bar(page).getByRole('button', { name: 'More actions' }).tap();
    const more = page.getByRole('menu', { name: 'More actions' });
    await expect(more).toBeVisible();
    await page.goBack();
    await expect(more).toHaveCount(0);
    await expect(bar(page)).toBeVisible();
    await bar(page).getByRole('button', { name: 'Done', exact: true }).tap();

    await button(page, 'Export').tap();
    const exporting = page.getByRole('dialog', { name: 'Export', exact: true });
    await exporting.getByRole('button', { name: 'Preview on phone' }).tap();
    const preview = page.getByRole('dialog', { name: /preview/i });
    await expect(preview).toBeVisible();
    await page.goBack();
    await expect(preview).toHaveCount(0);
    await expect(exporting).toBeVisible();
    await page.goBack();
    await expect(exporting).toHaveCount(0);

    // Closing with the X leaves nothing behind for Back to trip over.
    await dockTab(page, 'Text').tap();
    await button(page, 'Close Text').tap();
    await expect(sheet(page, 'Text')).toHaveCount(0);
    await page.goBack();
    await expect(button(page, 'Open Untitled')).toBeVisible();

    await button(page, 'Project actions for Untitled').tap();
    await page.getByRole('menuitem', { name: 'Rename' }).tap();
    await expect(page.getByRole('dialog', { name: 'Rename project' })).toBeVisible();
    await page.goBack();
    await expect(page.getByRole('dialog', { name: 'Rename project' })).toHaveCount(0);
    await expect(button(page, 'Open Untitled')).toBeVisible();
  });

  test('Back keeps the text that was being typed', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Text').tap();
    await page.getByRole('button', { name: 'Your headline Headline · 120px', exact: true }).tap();
    await expect(sheet(page, 'Text')).toHaveCount(0);
    const field = page.getByRole('textbox', { name: 'Edit text', exact: true });
    await expect(field).toBeFocused();
    await page.keyboard.insertText('Weekend plans');
    await page.goBack();
    await expect(field).toHaveCount(0);
    await expect.poll(async () => (await layers(page)).map((layer) => layer.text)).toEqual(['Weekend plans']);
    await expect(bar(page)).toBeVisible();
  });

  test('photos are added one tap after another, and Replace changes the picked one', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Photos').tap();
    const photos = sheet(page, 'Photos');
    await photos.getByLabel('Import media files').setInputFiles(await pictures(page));
    await expect(photos.getByText('Imported 3 media files.')).toBeVisible();
    await photos.getByAltText('a.png').tap();
    await photos.getByAltText('b.png').tap();
    await expect.poll(async () => (await layers(page)).length).toBe(2);
    const [first, second] = await layers(page);
    expect(second.x).toBeGreaterThan(first.x);
    await button(page, 'Close Photos').tap();
    await bar(page).getByRole('button', { name: 'Replace', exact: true }).tap();
    await expect(photos.getByText(/^Tap a photo to replace/)).toBeVisible();
    await photos.getByAltText('c.png').tap();
    await expect.poll(async () => (await layers(page))[1].assetId).not.toBe(second.assetId);
    expect(await layers(page)).toHaveLength(2);
  });

  test('the rotation handle of a photo that fills the slide can be reached', async ({ page }) => {
    await createCarousel(page);
    await page.evaluate(async () => {
      const path = '/src/editor/documentStore.ts';
      const store = (await import(path)).useDocumentStore.getState();
      store.addShapeLayer('rect', { x: 0, y: 0, width: store.doc.format.width, height: store.doc.format.height });
    });
    const handle = () => page.evaluate(() => {
      const stage = (window as unknown as { Konva: typeof import('konva').default }).Konva.stages[0];
      const at = stage.findOne('.rotater')!.getAbsolutePosition();
      return at.x > 18 && at.y > 18 && at.x < stage.width() - 18 && at.y < stage.height() - 18;
    });
    await expect.poll(handle).toBe(true);
    await bar(page).getByRole('button', { name: 'Edit', exact: true }).tap();
    await expect(sheet(page, 'Shape')).toBeVisible();
    await expect.poll(handle).toBe(true);
  });

  for (const [name, viewport] of [['row', { width: 390, height: 664 }], ['landscape column', { width: 740, height: 360 }]] as const) {
    test(`holding a slide lifts it to a new place in the ${name}`, async ({ page }) => {
      await page.setViewportSize(viewport);
      await createCarousel(page);
      for (let i = 0; i < 3; i++) await button(page, 'Add slide').tap();
      const tiles = page.locator('[data-slide-id]');
      await expect(tiles).toHaveCount(4);
      const order = () => tiles.evaluateAll((all) => all.map((tile) => (tile as HTMLElement).dataset.slideId));
      const before = await order();
      const [a, b, c, d] = before;
      const centre = async (index: number) => {
        await tiles.nth(index).scrollIntoViewIfNeeded();
        const box = (await tiles.nth(index).boundingBox())!;
        return { x: box.x + box.width / 2, y: box.y + box.height / 2 };
      };
      const client = await page.context().newCDPSession(page);
      const touch = (type: 'touchStart' | 'touchMove' | 'touchEnd' | 'touchCancel', at?: { x: number; y: number }) => client.send('Input.dispatchTouchEvent', { type, touchPoints: at ? [at] : [] });
      const marker = page.getByTestId('slide-drop-marker');
      const lifted = page.locator('.mobile-slide-lifted');
      const along = (at: { x: number; y: number }, by: number) => (name === 'row' ? { x: at.x + by, y: at.y } : { x: at.x, y: at.y + by });
      /** Holds the first slide, then moves it just past the middle of the third. */
      const liftFirst = async () => {
        const from = await centre(0);
        const to = await centre(2);
        await touch('touchStart', from);
        await expect(lifted).toBeVisible();
        await expect(marker).toHaveCount(0);
        await touch('touchMove', along(from, 20));
        await touch('touchMove', along(to, 8));
        await expect(marker).toBeVisible();
      };

      await liftFirst();
      await touch('touchCancel');
      await expect(lifted).toHaveCount(0);
      expect(await order()).toEqual(before);

      await liftFirst();
      await touch('touchEnd');
      await expect.poll(order).toEqual([b, c, a, d]);
      await expect(lifted).toHaveCount(0);
      // The moved slide is the one on screen, and letting go didn't count as a tap on it.
      await expect(button(page, 'Slide 3, selected. Tap for slide actions')).toBeVisible();
      await expect(page.getByRole('menu', { name: 'Slide actions' })).toHaveCount(0);
      await button(page, 'Undo').tap();
      await expect.poll(order).toEqual(before);

      // A press that moves before the hold scrolls or taps as usual.
      const start = await centre(0);
      await touch('touchStart', start);
      await touch('touchMove', along(start, 30));
      await touch('touchEnd');
      await expect(lifted).toHaveCount(0);
      expect(await order()).toEqual(before);
    });
  }
});
