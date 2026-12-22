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
});
