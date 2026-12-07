import { expect, test } from './fixtures/test';

const image = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=', 'base64');

test('an editable backup restores photos and edits as a new project', async ({ page }, testInfo) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Create carousel', exact: true }).click();
  await page.getByLabel('Import media files').setInputFiles({ name: 'original.png', mimeType: 'image/png', buffer: image });
  await page.getByAltText('original.png').click();
  await page.getByLabel('Crop zoom').fill('2');
  await page.getByRole('button', { name: 'Export Carousel', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'Export', exact: true });
  await dialog.getByRole('radio', { name: 'PNG', exact: true }).check();
  await expect(dialog.getByRole('radio', { name: 'HDR', exact: true })).toBeVisible();
  await expect(dialog.getByText('Checking HDR export support…', { exact: true })).toHaveCount(0);
  await page.screenshot({ path: testInfo.outputPath('web-photo-export.png') });
  const pending = page.waitForEvent('download');
  await dialog.getByRole('button', { name: 'Backup project', exact: true }).click();
  const backup = await pending;
  expect(backup.suggestedFilename()).toMatch(/\.openscrl$/);
  await dialog.getByRole('button', { name: 'Close Export', exact: true }).click();
  await page.getByTitle('Projects', { exact: true }).click();
  const chooser = page.waitForEvent('filechooser');
  await page.getByRole('button', { name: 'Restore backup', exact: true }).first().click();
  await (await chooser).setFiles((await backup.path())!);
  await expect(page.getByText('Backup restored as a new project.', { exact: true })).toBeVisible();
  const doc = await page.evaluate(async () => {
    const modulePath = '/src/editor/documentStore.ts';
    const { useDocumentStore } = await import(modulePath) as typeof import('../src/editor/documentStore');
    return useDocumentStore.getState().doc;
  });
  expect(doc.name).toMatch(/\(restored\)$/);
  expect(Object.values(doc.layers)[0]).toMatchObject({ cropScale: 2 });
  const media = page.getByRole('navigation', { name: 'Tools' }).getByRole('button', { name: 'Media', exact: true });
  if (await media.getAttribute('aria-pressed') !== 'true') await media.click();
  await expect(page.getByAltText('original.png')).toBeVisible();
});
