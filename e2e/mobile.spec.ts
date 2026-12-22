import { expect, test, type Page } from './fixtures/test';

const tinyPng = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=', 'base64');
/** Dock tab labels, in order. */
const TOOL_TAB_LABELS = ['Photos', 'Grids', 'Text', 'Shapes', 'Canvas', 'Layers'];

const dock = (page: Page) => page.getByRole('tablist', { name: 'Editor tools' });
const dockTab = (page: Page, name: string) => dock(page).getByRole('tab', { name, exact: true });
const sheetRegion = (page: Page, title: string) => page.getByRole('region', { name: title, exact: true });
const selectionBar = (page: Page) => page.getByRole('toolbar', { name: 'Selection actions' });
const addSlideButton = (page: Page) => page.getByRole('button', { name: 'Add slide', exact: true });
const undoButton = (page: Page) => page.getByRole('button', { name: 'Undo', exact: true });
const redoButton = (page: Page) => page.getByRole('button', { name: 'Redo', exact: true });

/** Home screen -> "Create carousel" -> mobile editor. */
async function createCarousel(page: Page) {
  await page.goto('/');
  await page.getByRole('button', { name: 'Create carousel', exact: true }).tap();
  await expect(page.getByRole('button', { name: 'Projects', exact: true })).toBeVisible();
  await expect(dock(page)).toBeVisible();
}

/** Adds a rectangle from the Shapes sheet, which closes and leaves the new shape selected. */
async function addRectangle(page: Page) {
  await dockTab(page, 'Shapes').tap();
  await sheetRegion(page, 'Shapes').getByRole('button', { name: 'Rectangle', exact: true }).tap();
  await expect(sheetRegion(page, 'Shapes')).toHaveCount(0);
}

test.describe('mobile editor', () => {
  test.use({ viewport: { width: 393, height: 852 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });

  test('keyboard export is modal and view commands survive sheet resizing until Fit', async ({ page }) => {
    await createCarousel(page);
    await addSlideButton(page).tap();
    await page.keyboard.press('w');
    const fit = page.getByRole('button', { name: 'Zoom to fit' });
    await expect(fit).toBeVisible();
    await page.keyboard.press('Shift+0');
    const zoom = () => page.evaluate(async () => {
      const path = '/src/editor/sessionStore.ts';
      return (await import(path)).useEditorSession.getState().zoom;
    });
    await expect.poll(zoom).toBe(1);
    await dockTab(page, 'Photos').tap();
    await expect(sheetRegion(page, 'Photos')).toBeVisible();
    await expect.poll(zoom).toBe(1);
    await fit.tap();
    await expect(fit).toHaveCount(0);
    await expect.poll(zoom).toBeLessThan(1);
    await dockTab(page, 'Photos').tap();
    await addRectangle(page);
    await page.keyboard.press('Control+Shift+e');
    const dialog = page.getByRole('dialog', { name: 'Export', exact: true });
    await expect(dialog.getByRole('button', { name: 'Close Export' })).toBeVisible();
    await page.keyboard.press('Delete');
    await page.keyboard.press('Escape');
    await expect(selectionBar(page).getByLabel('Selected: Shape')).toBeVisible();
    await page.getByRole('button', { name: /Slide 2, selected/ }).tap();
    await page.getByRole('menuitem', { name: 'Slide design' }).tap();
    const design = sheetRegion(page, 'Slide design');
    await expect(design).toBeVisible();
    await design.getByRole('button', { name: 'Wide view' }).tap();
    await expect(fit).toBeVisible();
    await fit.tap();
    await expect(fit).toHaveCount(0);
  });

  test('manages saved projects and downloads a backup while staying on Home', async ({ page }) => {
    await createCarousel(page);
    await page.getByRole('button', { name: 'Projects', exact: true }).tap();
    const actions = (name: string) => page.getByRole('button', { name: `Project actions for ${name}`, exact: true });
    await actions('Untitled').tap();
    await page.getByRole('menuitem', { name: 'Rename' }).tap();
    const rename = page.getByRole('dialog', { name: 'Rename project' });
    const nameField = rename.getByRole('textbox', { name: 'Project name' });
    await expect(nameField).toHaveValue('Untitled');
    await nameField.fill('Not kept');
    await rename.getByRole('button', { name: 'Cancel' }).tap();
    await expect(rename).toHaveCount(0);
    await expect(actions('Untitled')).toBeFocused();
    await actions('Untitled').tap();
    await page.getByRole('menuitem', { name: 'Rename' }).tap();
    await nameField.fill('Travel');
    await nameField.press('Enter');
    await expect(rename).toHaveCount(0);
    await actions('Travel').tap();
    await page.getByRole('menuitem', { name: 'Duplicate' }).tap();
    await page.getByLabel('Sort projects').selectOption('name');
    await actions('Travel copy').tap();
    const [download] = await Promise.all([
      page.waitForEvent('download'),
      page.getByRole('menuitem', { name: 'Back up' }).tap(),
    ]);
    expect(download.suggestedFilename()).toBe('Travel_copy.openscrl');
    await actions('Travel').tap();
    await page.getByRole('menuitem', { name: 'Delete' }).tap();
    const remove = page.getByRole('dialog', { name: 'Delete “Travel”?' });
    await expect(remove.getByRole('button', { name: 'Cancel' })).toBeFocused();
    const [safety] = await Promise.all([
      page.waitForEvent('download'),
      remove.getByRole('button', { name: 'Back up first' }).tap(),
    ]);
    expect(safety.suggestedFilename()).toBe('Travel.openscrl');
    await expect(remove.getByRole('status')).toContainText('Backup download started');
    await expect(actions('Travel')).toHaveCount(1);
    await remove.getByRole('button', { name: 'Delete' }).tap();
    await expect(actions('Travel')).toHaveCount(0);
    await page.reload();
    await expect(actions('Travel copy')).toBeVisible();
    await expect(actions('Travel')).toHaveCount(0);
  });

  test('Layers keeps bulk actions and inline text does not reopen on another selection', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Text').tap();
    const inline = page.getByRole('textbox', { name: 'Edit text', exact: true });
    await page.getByRole('button', { name: 'Add text box' }).tap();
    await expect(inline).toBeFocused();
    await page.keyboard.insertText('First');
    await page.getByRole('button', { name: 'Done editing text' }).tap();
    const more = selectionBar(page).getByRole('button', { name: 'More actions' });
    await selectionBar(page).getByRole('button', { name: 'Edit text' }).tap();
    await expect(inline).toBeFocused();
    await expect(inline).toHaveValue('First');
    await page.keyboard.press('Escape');
    await selectionBar(page).getByRole('button', { name: 'Duplicate' }).tap();
    await expect(inline).toHaveCount(0);
    await more.tap();
    await page.getByRole('menuitem', { name: 'Layers', exact: true }).tap();
    const layers = sheetRegion(page, 'Layers');
    await expect(layers.getByRole('button', { name: 'Select', exact: true })).toHaveAttribute('aria-pressed', 'true');
    await layers.getByRole('option').last().tap();
    await expect(selectionBar(page).getByLabel('Selected: 2 layers')).toBeVisible();
    await selectionBar(page).getByRole('button', { name: 'Delete' }).tap();
    await expect(layers.getByText('Empty slide')).toBeVisible();
  });

  test('fresh profile shows the mobile home and "Create carousel" opens the mobile editor', async ({ page }) => {

    await test.step('Mobile home instead of the desktop landing page', async () => {
      await page.goto('/');
      await expect(page.getByRole('heading', { name: 'Open-SCRL', level: 1 })).toBeVisible();
      await expect(page.getByRole('button', { name: 'Create carousel', exact: true })).toBeVisible();
      await expect(page.getByRole('heading', { name: 'No carousels yet' })).toBeVisible();
      await expect(page.locator('.home-phone')).toBeVisible();
      await expect(page.locator('.home-desktop')).toHaveCount(0);
    });

    await test.step('"Create carousel" opens the mobile editor', async () => {
      await page.getByRole('button', { name: 'Create carousel', exact: true }).tap();
      await expect(page.getByRole('button', { name: 'Projects', exact: true })).toBeVisible();
      await expect(dock(page).getByRole('tab')).toHaveText(TOOL_TAB_LABELS);
      await expect(page.getByRole('heading', { name: 'No carousels yet' })).toHaveCount(0);
    });
  });

  test('dock tabs open, switch, and close their sheets; the slide strip hides while a sheet is open', async ({ page }) => {
    await createCarousel(page);
    await expect(addSlideButton(page)).toBeVisible();

    for (const name of TOOL_TAB_LABELS) {
      await test.step(`${name} tab opens its sheet, and tapping it again closes the sheet`, async () => {
        await dockTab(page, name).tap();
        await expect(dockTab(page, name)).toHaveAttribute('aria-selected', 'true');
        await expect(sheetRegion(page, name)).toBeVisible();
        await expect(addSlideButton(page)).toBeHidden();

        await dockTab(page, name).tap();
        await expect(sheetRegion(page, name)).toHaveCount(0);
        await expect(dockTab(page, name)).toHaveAttribute('aria-selected', 'false');
        await expect(addSlideButton(page)).toBeVisible();
      });
    }

    await test.step('Tapping another tab switches the sheet', async () => {
      await dockTab(page, 'Photos').tap();
      await expect(sheetRegion(page, 'Photos')).toBeVisible();
      await dockTab(page, 'Text').tap();
      await expect(sheetRegion(page, 'Text')).toBeVisible();
      await expect(sheetRegion(page, 'Photos')).toHaveCount(0);
      await expect(dockTab(page, 'Photos')).toHaveAttribute('aria-selected', 'false');
      await expect(dockTab(page, 'Text')).toHaveAttribute('aria-selected', 'true');
    });

    await test.step('The sheet close button closes it', async () => {
      await dockTab(page, 'Shapes').tap();
      await expect(sheetRegion(page, 'Shapes')).toBeVisible();
      await page.getByRole('button', { name: 'Close Shapes', exact: true }).tap();
      await expect(sheetRegion(page, 'Shapes')).toHaveCount(0);
      await expect(dockTab(page, 'Shapes')).toHaveAttribute('aria-selected', 'false');
      await expect(addSlideButton(page)).toBeVisible();
    });
  });

  test('adding a shape selects it; the selection bar replaces the dock and Done restores it', async ({ page }) => {
    await createCarousel(page);

    await test.step('Shape added from the Shapes sheet is selected and the selection bar shows', async () => {
      await addRectangle(page);
      await expect(selectionBar(page)).toBeVisible();
      await expect(page.getByRole('status', { name: 'Selected: Shape' })).toBeVisible();
      await expect(selectionBar(page).getByRole('button', { name: 'Edit', exact: true })).toBeVisible();
      await expect(selectionBar(page).getByRole('button', { name: 'Duplicate', exact: true })).toBeVisible();
      await expect(selectionBar(page).getByRole('button', { name: 'Delete', exact: true })).toBeVisible();
      await expect(dock(page)).toHaveCount(0);
    });

    await test.step('No label is clipped, and More holds the arrange and lock actions', async () => {
      await expect.poll(() => selectionBar(page).evaluate((bar) =>
        [...bar.querySelectorAll('button')].filter((button) => {
          const label = button.querySelector('span');
          if (!label) return false;
          const box = label.getBoundingClientRect();
          const room = button.getBoundingClientRect();
          return box.left < room.left - 0.5 || box.right > room.right + 0.5;
        }).map((button) => button.textContent),
      )).toEqual([]);

      const more = selectionBar(page).getByRole('button', { name: 'More actions', exact: true });
      const menu = page.getByRole('menu', { name: 'More actions', exact: true });
      await more.tap();
      for (const name of ['Forward', 'Backward', 'Lock']) await expect(menu.getByRole('menuitem', { name, exact: true })).toBeVisible();
      const row = await menu.getByRole('menuitem', { name: 'Lock', exact: true }).boundingBox();
      expect(row?.height).toBeGreaterThanOrEqual(44);
      await page.keyboard.press('Escape');
      await expect(menu).toHaveCount(0);
      await expect(more).toBeFocused();

      await more.tap();
      await menu.getByRole('menuitem', { name: 'Lock', exact: true }).tap();
      await expect(menu).toHaveCount(0);
      await more.tap();
      await menu.getByRole('menuitem', { name: 'Unlock', exact: true }).tap();
      await expect(menu).toHaveCount(0);
    });

    await test.step('Duplicate adds a second layer', async () => {
      await selectionBar(page).getByRole('button', { name: 'Duplicate', exact: true }).tap();
      await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
      await expect(selectionBar(page)).toHaveCount(0);
      await expect(dock(page)).toBeVisible();

      await dockTab(page, 'Layers').tap();
      await expect(sheetRegion(page, 'Layers').getByRole('option')).toHaveCount(2);
      // Selecting a row from the Layers sheet brings the selection bar back once the sheet closes.
      await sheetRegion(page, 'Layers').getByRole('option').first().tap();
      await dockTab(page, 'Layers').tap();
      await expect(sheetRegion(page, 'Layers')).toHaveCount(0);
      await expect(selectionBar(page)).toBeVisible();
    });

    await test.step('Edit opens the inspector; Done clears the selection and restores the dock', async () => {
      await selectionBar(page).getByRole('button', { name: 'Edit', exact: true }).tap();
      await expect(sheetRegion(page, 'Shape')).toBeVisible();
      await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
      await expect(selectionBar(page)).toHaveCount(0);
      await expect(sheetRegion(page, 'Shape')).toHaveCount(0);
      await expect(dock(page)).toBeVisible();
      await expect(dockTab(page, 'Layers')).toHaveAttribute('aria-selected', 'false');
    });
  });

  test('top bar undo and redo revert and restore an added shape', async ({ page }) => {
    await createCarousel(page);
    await expect(undoButton(page)).toBeDisabled();

    await test.step('Adding a shape enables Undo', async () => {
      await addRectangle(page);
      await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
      await expect(undoButton(page)).toBeEnabled();
      await expect(redoButton(page)).toBeDisabled();
    });

    await test.step('Undo removes the shape and enables Redo', async () => {
      await undoButton(page).tap();
      await expect(redoButton(page)).toBeEnabled();
      await dockTab(page, 'Layers').tap();
      await expect(sheetRegion(page, 'Layers').getByText('Empty slide')).toBeVisible();
      await dockTab(page, 'Layers').tap();
      await expect(sheetRegion(page, 'Layers')).toHaveCount(0);
    });

    await test.step('Redo restores the shape', async () => {
      await redoButton(page).tap();
      await expect(redoButton(page)).toBeDisabled();
      await dockTab(page, 'Layers').tap();
      await expect(sheetRegion(page, 'Layers').getByRole('option')).toHaveCount(1);
      await dockTab(page, 'Layers').tap();
    });
  });

  test('the slide strip adds a slide and the slide actions menu deletes it again', async ({ page }) => {
    await createCarousel(page);
    await expect(page.getByRole('status', { name: 'Slide 1 of 1' })).toBeVisible();

    await test.step('"+" tile adds a second slide', async () => {
      await addSlideButton(page).tap();
      await expect(page.getByRole('status', { name: 'Slide 2 of 2' })).toBeVisible();
      await expect(page.getByRole('button', { name: /^Slide \d/ })).toHaveCount(2);
    });

    await test.step('Tapping the selected thumbnail opens slide actions', async () => {
      await page.getByRole('button', { name: /^Slide 2, selected/ }).tap();
      const menu = page.getByRole('menu', { name: 'Slide actions' });
      await expect(menu).toBeVisible();
      await expect(menu.getByRole('menuitem', { name: 'Duplicate', exact: true })).toBeVisible();
      await expect(menu.getByRole('menuitem', { name: 'Delete', exact: true })).toBeVisible();
    });

    await test.step('Delete returns the project to one slide', async () => {
      await page.getByRole('menu', { name: 'Slide actions' }).getByRole('menuitem', { name: 'Delete', exact: true }).tap();
      await expect(page.getByRole('menu', { name: 'Slide actions' })).toHaveCount(0);
      await expect(page.getByRole('status', { name: 'Slide 1 of 1' })).toBeVisible();
      await expect(page.getByRole('button', { name: /^Slide \d/ })).toHaveCount(1);
    });
  });

  test('text can be edited by double-tapping the canvas and through its properties', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Text').tap();
    await page.getByRole('button', { name: 'Add text box', exact: true }).tap();
    await expect(page.getByRole('textbox', { name: 'Edit text', exact: true })).toBeFocused();
    // The sheet makes way for typing at full size.
    await expect(sheetRegion(page, 'Text')).toHaveCount(0);
    await page.getByRole('button', { name: 'Done editing text', exact: true }).tap();
    const point = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const bounds = stage.findOne('.layer')!.getClientRect();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
    });
    await page.touchscreen.tap(point.x, point.y);
    await page.touchscreen.tap(point.x, point.y);
    const inline = page.getByRole('textbox', { name: 'Edit text', exact: true });
    await expect(inline).toBeVisible();
    await expect(inline).toBeFocused();
    await page.keyboard.insertText('Edited on the canvas');
    await expect(inline).toHaveValue('Edited on the canvas');
    await page.setViewportSize({ width: 393, height: 380 });
    await expect(inline).toBeFocused();
    await page.getByRole('button', { name: 'Done editing text', exact: true }).tap();
    await expect(inline).toHaveCount(0);
    await page.setViewportSize({ width: 393, height: 852 });
    await selectionBar(page).getByRole('button', { name: 'Style', exact: true }).tap();
    const content = page.getByRole('textbox', { name: 'Text content', exact: true });
    await expect(content).toHaveValue('Edited on the canvas');
    await content.tap();
    await expect(content).toBeFocused();
    await content.selectText();
    await page.keyboard.insertText('Edited in properties');
    await page.setViewportSize({ width: 393, height: 380 });
    await expect(content).toBeFocused();
    await content.press('End');
    const client = await page.context().newCDPSession(page);
    await client.send('Input.imeSetComposition', { text: ' café', selectionStart: 5, selectionEnd: 5 });
    await client.send('Input.insertText', { text: ' café' });
    await expect(content).toHaveValue('Edited in properties café');
    await page.getByRole('button', { name: 'Close Text', exact: true }).tap();
    await page.setViewportSize({ width: 393, height: 852 });
    await selectionBar(page).getByRole('button', { name: 'Style', exact: true }).tap();
    await expect(content).toHaveValue('Edited in properties café');
  });

  test('text moved onto another slide stays reachable when selecting, dragging and editing', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Text').tap();
    await page.getByRole('button', { name: 'Your headline Headline · 120px', exact: true }).tap();
    await page.getByRole('button', { name: 'Done editing text', exact: true }).tap();
    await addSlideButton(page).tap();
    await page.getByRole('button', { name: 'Slide 1', exact: true }).tap();

    const frame = () => page.evaluate(() => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const node = stage.findOne<import('konva').default.Group>('.layer');
      const shape = node?.findOne<import('konva').default.Shape>('Shape');
      if (!node || !shape) return null;
      const local = shape.getAbsoluteTransform().point({ x: shape.width() * .35, y: shape.height() / 2 });
      const rect = stage.content.getBoundingClientRect();
      return { x: rect.left + local.x, y: rect.top + local.y, layerX: node.x(), scroll: document.querySelector('[data-testid="canvas-scroll"]')!.scrollLeft };
    });
    await expect.poll(frame).not.toBeNull();
    const original = (await frame())!;
    await page.touchscreen.tap(original.x, original.y);
    await selectionBar(page).getByRole('button', { name: 'Style', exact: true }).tap();
    await page.getByRole('tab', { name: 'Layout', exact: true }).tap();
    const x = page.getByRole('spinbutton', { name: 'X position', exact: true });
    // Moving beyond one slide width keeps the layer's document owner on slide 1.
    // Set up that position through the inspector, without changing slide ownership.
    await x.fill(String(Number(await x.inputValue()) + 1080));
    await x.press('Tab');
    await page.getByRole('button', { name: 'Close Text', exact: true }).tap();
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await page.getByRole('button', { name: 'Slide 2', exact: true }).tap();
    await expect.poll(frame).not.toBeNull();
    const before = (await frame())!;
    await page.touchscreen.tap(before.x, before.y);
    await expect(page.getByRole('status', { name: 'Selected: Text' })).toBeVisible();
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(before.scroll, 0);

    // A first drag on the deselected layer must move it, even though its owner differs.
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await page.getByRole('button', { name: 'Slide 2', exact: true }).tap();
    const start = (await frame())!;
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: start.x, y: start.y, id: 1 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: start.x + 12, y: start.y + 8, id: 1 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: start.x + 36, y: start.y + 24, id: 1 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(async () => (await frame())?.layerX ?? 0).toBeGreaterThan(start.layerX + 50);
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(start.scroll, 0);

    const moved = (await frame())!;
    await page.touchscreen.tap(moved.x, moved.y);
    await page.touchscreen.tap(moved.x, moved.y);
    const inline = page.getByRole('textbox', { name: 'Edit text', exact: true });
    await expect(inline).toBeFocused();
    await page.keyboard.insertText('Edited on slide two');
    await page.setViewportSize({ width: 393, height: 380 });
    await expect(inline).toBeFocused();
    await page.getByRole('button', { name: 'Done editing text', exact: true }).tap();
    await page.setViewportSize({ width: 393, height: 852 });
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(start.scroll, 0);
    await selectionBar(page).getByRole('button', { name: 'Style', exact: true }).tap();
    // The inspector reopens on the tab it was left on.
    await page.getByRole('tab', { name: 'Text', exact: true }).tap();
    await expect(page.getByRole('textbox', { name: 'Text content', exact: true })).toHaveValue('Edited on slide two');
    await page.getByRole('button', { name: 'Close Text', exact: true }).tap();

    // Zoom out on blank canvas, then reselect on the second slide at that zoom.
    const blank = await page.locator('.konvajs-content').boundingBox();
    const y = blank!.y + blank!.height * .85;
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: 76, y, id: 2 }, { x: 316, y, id: 3 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: 124, y, id: 2 }, { x: 268, y, id: 3 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await page.getByRole('button', { name: 'Slide 2', exact: true }).tap();
    const zoomed = (await frame())!;
    expect(zoomed.scroll).toBeLessThan(start.scroll);
    await page.touchscreen.tap(zoomed.x, zoomed.y);
    await expect(page.getByRole('status', { name: 'Selected: Text' })).toBeVisible();
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(zoomed.scroll, 0);
    const resetPoint = await page.locator('.konvajs-content').boundingBox();
    await page.touchscreen.tap(196, resetPoint!.y + resetPoint!.height * .85);
    await page.touchscreen.tap(196, resetPoint!.y + resetPoint!.height * .85);
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(start.scroll, 0);

    // Explicit thumbnail navigation still changes the viewport.
    await page.getByRole('button', { name: 'Slide 1', exact: true }).tap();
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBe(0);
    await page.getByRole('button', { name: 'Projects', exact: true }).tap();
    await expect(page.getByRole('button', { name: 'Create carousel', exact: true })).toBeVisible();
    await page.reload();
    await page.getByRole('button', { name: 'Open Untitled', exact: true }).tap();
    await expect(dock(page)).toBeVisible();
    await page.getByRole('button', { name: 'Slide 2', exact: true }).tap();
    await expect.poll(frame).not.toBeNull();
    const reopened = (await frame())!;
    await page.touchscreen.tap(reopened.x, reopened.y);
    await expect(page.getByRole('status', { name: 'Selected: Text' })).toBeVisible();
    await expect.poll(() => page.getByTestId('canvas-scroll').evaluate((el) => el.scrollLeft)).toBeCloseTo(reopened.scroll, 0);
  });

  for (const layout of ['blank slide', 'filled grid'] as const) {
    for (const hitMap of ['normal', 'empty', 'wrong layer'] as const) {
      test(`touch selects a title over a photo on a ${layout} with a ${hitMap} hit map after reopening`, async ({ page }) => {
        const point = (kind: 'image' | 'text') => page.evaluate((kind) => {
          const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
          const stage = Konva.stages[0];
          const nodes = stage.find('.layer');
          const node = (kind === 'image' ? nodes[0] : nodes.at(-1)) as import('konva').default.Group;
          const shape = node.getChildren()[0] as import('konva').default.Shape;
          const local = node.getAbsoluteTransform().point({ x: shape.width() * (kind === 'image' ? .5 : .35), y: shape.height() * (kind === 'image' ? .8 : .5) });
          const bounds = stage.container().getBoundingClientRect();
          return { x: bounds.left + local.x, y: bounds.top + local.y };
        }, kind);
        if (layout === 'filled grid') {
          await page.goto('/');
          await page.locator('.home-grid-options > summary').tap();
          await page.getByRole('button', { name: 'Start with 2 side grid', exact: true }).tap();
          await expect(dock(page)).toBeVisible();
          const photo = await point('image');
          await page.touchscreen.tap(photo.x, photo.y);
          await expect(sheetRegion(page, 'Photos')).toBeVisible();
        } else {
          await createCarousel(page);
          await dockTab(page, 'Photos').tap();
        }
        // A landscape photo with light pixels keeps the dark title visible over it.
        const png = await page.evaluate(() => {
          const canvas = document.createElement('canvas');
          canvas.width = 640; canvas.height = 480;
          const context = canvas.getContext('2d')!;
          context.fillStyle = '#e2e8f0'; context.fillRect(0, 0, canvas.width, canvas.height);
          return canvas.toDataURL('image/png').split(',')[1];
        });
        await page.locator('input[type=file]').setInputFiles({ name: 'photo.png', mimeType: 'image/png', buffer: Buffer.from(png, 'base64') });
        await expect(page.getByText('Imported 1 media file.')).toBeVisible();
        // The tapped frame takes the import by itself.
        if (layout === 'blank slide') await sheetRegion(page, 'Photos').getByAltText('photo.png').tap();
        await page.getByRole('button', { name: 'Close Photos', exact: true }).tap();
        await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
        await dockTab(page, 'Text').tap();
        await page.getByRole('button', { name: 'Your headline Headline · 120px', exact: true }).tap();
        await page.getByRole('button', { name: 'Done editing text', exact: true }).tap();
        await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();

        const selectBoth = async () => {
          await expect.poll(() => page.evaluate(() => {
            const Konva = (window as unknown as Window & { Konva?: typeof import('konva').default }).Konva;
            return Konva?.stages[0]?.find('.layer').length ?? 0;
          })).toBe(layout === 'filled grid' ? 3 : 2);
          // Match the phone trace: bitmap reads may miss everything or name the
          // photo underneath visible text. Touch must still follow the drawn stack.
          if (hitMap !== 'normal') await page.evaluate((hitMap) => {
            const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
            Konva.Layer.prototype.getIntersection = () => hitMap === 'empty' ? null : Konva.stages[0].findOne<import('konva').default.Group>('.layer')!.findOne<import('konva').default.Shape>('Shape')!;
          }, hitMap);
          for (let i = 0; i < 3; i++) {
            const title = await point('text');
            await page.touchscreen.tap(title.x, title.y);
            await expect(page.getByRole('status', { name: 'Selected: Text' })).toBeVisible();
            const photo = await point('image');
            await page.touchscreen.tap(photo.x, photo.y);
            await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
            await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
          }
        };
        await selectBoth();
        await page.getByRole('button', { name: 'Projects', exact: true }).tap();
        await expect(page.getByRole('button', { name: 'Create carousel', exact: true })).toBeVisible();
        await page.reload();
        await page.getByRole('button', { name: 'Open Untitled', exact: true }).tap();
        await expect(dock(page)).toBeVisible();
        await selectBoth();
      });
    }
  }

  test('geometric touch hits respect rotated shape corners and thin targets', async ({ page }) => {
    await createCarousel(page);
    await addRectangle(page);
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await dockTab(page, 'Shapes').tap();
    await sheetRegion(page, 'Shapes').getByRole('button', { name: 'Ellipse', exact: true }).tap();
    const ids = await page.evaluate(async () => {
      const path = '/src/store/editor.ts';
      const { useEditor } = await import(path) as typeof import('../src/store/editor');
      const shapes = Object.values(useEditor.getState().doc.layers).filter((layer) => layer.kind === 'shape');
      // Stacked on the same centre, so only the rotated outline tells them apart.
      useEditor.getState().updateLayer(shapes[1].id, { x: shapes[0].x, y: shapes[0].y, rotation: 90 });
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      Konva.Layer.prototype.getIntersection = () => null;
      return shapes.map((shape) => shape.id);
    });
    const point = (id: string, x: number, y: number) => page.evaluate(({ id, x, y }) => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const shape = stage.findOne<import('konva').default.Group>(`#${id}`)!.findOne<import('konva').default.Shape>('Shape')!;
      const p = shape.getAbsoluteTransform().point({ x: shape.width() * x, y: y < 0 ? y / Math.abs(shape.getAbsoluteScale().y) : shape.height() * y });
      const rect = stage.container().getBoundingClientRect();
      return { x: rect.left + p.x, y: rect.top + p.y };
    }, { id, x, y });
    const selected = () => page.evaluate(() => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      return Konva.stages[0].findOne<import('konva').default.Transformer>('Transformer')!.nodes()[0]?.id();
    });
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    const corner = await point(ids[1], .25, .05);
    await page.touchscreen.tap(corner.x, corner.y);
    await expect.poll(selected).toBe(ids[0]);
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    const centre = await point(ids[1], .5, .5);
    await page.touchscreen.tap(centre.x, centre.y);
    await expect.poll(selected).toBe(ids[1]);
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await dockTab(page, 'Shapes').tap();
    await sheetRegion(page, 'Shapes').getByRole('button', { name: 'Divider', exact: true }).tap();
    const divider = await selected();
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    const near = await point(divider!, .5, -10);
    await page.touchscreen.tap(near.x, near.y);
    await expect.poll(selected).toBe(divider);
  });

  test('grid photo frames can be selected by touching the canvas', async ({ page }) => {
    await page.goto('/');
    await page.locator('.home-grid-options > summary').tap();
    await page.getByRole('button', { name: 'Start with 2 side grid', exact: true }).tap();
    await expect(dock(page)).toBeVisible();
    const point = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const bounds = stage.findOne('.layer')!.getClientRect();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
    });
    await page.touchscreen.tap(point.x, point.y);
    // An empty frame has one thing to do, so its tap goes straight to the photos.
    const photos = sheetRegion(page, 'Photos');
    await expect(photos).toBeVisible();
    await photos.getByLabel('Import media files').setInputFiles({ name: 'tiny.png', mimeType: 'image/png', buffer: tinyPng });
    const frames = () => page.evaluate(async () => {
      const [docs, sessions] = ['/src/editor/documentStore.ts', '/src/editor/sessionStore.ts'];
      const { doc } = (await import(docs)).useDocumentStore.getState();
      const order: string[] = doc.slides[doc.slideOrder[0]].layerOrder;
      return { filled: order.map((id) => !!doc.layers[id].assetId), selected: order.indexOf((await import(sessions)).useEditorSession.getState().selectedLayerId) };
    });
    await expect.poll(frames).toEqual({ filled: [true, false], selected: 1 });
    await photos.getByAltText('tiny.png').tap();
    await expect.poll(frames).toEqual({ filled: [true, true], selected: 1 });
    await page.getByRole('button', { name: 'Close Photos', exact: true }).tap();
    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
    // A filled frame is an ordinary photo again: tapping it only selects it.
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await page.touchscreen.tap(point.x, point.y);
    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
    await expect(photos).toHaveCount(0);
  });

  test('an imported photo can be selected, dragged and resized with an empty bitmap hit map', async ({ page }) => {
    await page.addInitScript(() => {
      const state = window as Window & { dropPhotoTouchEnd?: boolean };
      window.addEventListener('touchend', (event) => {
        if (!state.dropPhotoTouchEnd) return;
        state.dropPhotoTouchEnd = false;
        event.stopImmediatePropagation();
      }, true);
    });
    await createCarousel(page);

    await dockTab(page, 'Photos').tap();
    await expect(sheetRegion(page, 'Photos')).toBeVisible();
    await page.locator('input[type=file]').setInputFiles({ name: 'tiny.png', mimeType: 'image/png', buffer: tinyPng });
    await expect(page.getByText('Imported 1 media file.')).toBeVisible();

    await sheetRegion(page, 'Photos').getByAltText('tiny.png').tap();
    await page.getByRole('button', { name: 'Close Photos', exact: true }).tap();

    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
    await expect(selectionBar(page).getByRole('button', { name: 'Replace', exact: true })).toBeVisible();

    await page.evaluate(() => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      Konva.Layer.prototype.getIntersection = () => null;
    });

    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    const point = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const node = stage.findOne('.layer')!;
      const bounds = node.getClientRect();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
    });
    await page.touchscreen.tap(point.x, point.y);
    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();

    const photoFrame = () => page.evaluate(async () => {
      const path = '/src/editor/documentStore.ts';
      const { useDocumentStore } = await import(path) as typeof import('../src/editor/documentStore');
      const layer = Object.values(useDocumentStore.getState().doc.layers)[0];
      return { x: layer.x, y: layer.y, width: layer.width, height: layer.height, rotation: layer.rotation };
    });
    const before = await photoFrame();
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...point, id: 9 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: point.x + 24, y: point.y + 18, id: 9 }] });
    const isDragging = () => page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      return Konva.isDragging();
    });
    await expect.poll(isDragging).toBe(true);
    // An interrupted stream can end without the pointer Konva expects. It must
    // still release the drag and restore the hit canvas for the next touch.
    await page.locator('.konvajs-content canvas').first().evaluate((canvas) => {
      canvas.dispatchEvent(new TouchEvent('touchcancel', { bubbles: true, touches: [], changedTouches: [] }));
    });
    await expect.poll(isDragging).toBe(false);
    await expect.poll(photoFrame).toEqual(before);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });

    // Lose one terminal event, as when a touch stream is interrupted. The next
    // first finger must finish the old move and start a new one at that point.
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...point, id: 8 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: point.x + 32, y: point.y + 22, id: 8 }] });
    await page.evaluate(() => { (window as Window & { dropPhotoTouchEnd?: boolean }).dropPhotoTouchEnd = true; });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(isDragging).toBe(true);
    await expect.poll(photoFrame).toEqual(before);
    const resume = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const bounds = stage.findOne('.layer')!.getClientRect();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
    });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...resume, id: 7 }] });
    await expect.poll(photoFrame).not.toEqual(before);
    const resumed = await photoFrame();
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: resume.x + 24, y: resume.y + 18, id: 7 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(photoFrame).not.toEqual(resumed);
    await expect.poll(isDragging).toBe(false);
    await undoButton(page).tap();
    await undoButton(page).tap();
    await expect.poll(photoFrame).toEqual(before);

    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: point.x, y: point.y, id: 1 }] });
    for (let step = 1; step <= 5; step++) {
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: point.x + step * 8, y: point.y + step * 5, id: 1 }] });
    }
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(photoFrame).not.toEqual(before);

    // A move must leave the photo touchable at its new position, without Undo
    // forcing another redraw or a refresh resetting the gesture state.
    for (let repeat = 0; repeat < 3; repeat++) {
      const moved = await photoFrame();
      await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
      const nextPoint = await page.evaluate(async () => {
        const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
        const stage = Konva.stages[0];
        const bounds = stage.findOne('.layer')!.getClientRect();
        const container = stage.container().getBoundingClientRect();
        return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
      });
      await page.touchscreen.tap(nextPoint.x, nextPoint.y);
      await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...nextPoint, id: repeat + 3 }] });
      for (let step = 1; step <= 5; step++) {
        await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: nextPoint.x - step * 7, y: nextPoint.y + step * 4, id: repeat + 3 }] });
      }
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
      await expect.poll(photoFrame).not.toEqual(moved);
    }
    for (let repeat = 0; repeat < 3; repeat++) await undoButton(page).tap();
    await undoButton(page).tap();
    await expect.poll(photoFrame).toEqual(before);

    const corner = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const node = stage.findOne<import('konva').default.Transformer>('Transformer')!.findOne('.bottom-right')!;
      const position = node.getAbsolutePosition();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + position.x, y: container.top + position.y };
    });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...corner, id: 1 }] });
    for (let step = 1; step <= 5; step++) {
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: corner.x + step * 5, y: corner.y + step * 5, id: 1 }] });
    }
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(async () => (await photoFrame()).width).toBeGreaterThan(before.width);
    await undoButton(page).tap();
    await expect.poll(photoFrame).toEqual(before);

    const fingers = (spread: number) => [
      { x: point.x - spread, y: point.y, id: 1 },
      { x: point.x + spread, y: point.y, id: 2 },
    ];
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: fingers(40).slice(0, 1) });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: fingers(40) });
    for (let spread = 45; spread <= 60; spread += 5) {
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: fingers(spread) });
    }
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: fingers(60).slice(0, 1) });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(async () => (await photoFrame()).width).toBeGreaterThan(before.width);
    await undoButton(page).tap();
    await expect.poll(photoFrame).toEqual(before);
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    await page.touchscreen.tap(point.x, point.y);
    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
    await cdp.detach();
  });

  test('a cancelled photo resize releases the handle and leaves the photo touchable', async ({ page }) => {
    await createCarousel(page);
    await dockTab(page, 'Photos').tap();
    await page.locator('input[type=file]').setInputFiles({ name: 'tiny.png', mimeType: 'image/png', buffer: tinyPng });
    await sheetRegion(page, 'Photos').getByAltText('tiny.png').tap();
    await page.getByRole('button', { name: 'Close Photos', exact: true }).tap();

    const frame = () => page.evaluate(async () => {
      const path = '/src/editor/documentStore.ts';
      const { useDocumentStore } = await import(path) as typeof import('../src/editor/documentStore');
      const layer = Object.values(useDocumentStore.getState().doc.layers)[0];
      return { x: layer.x, y: layer.y, width: layer.width, height: layer.height };
    });
    const before = await frame();
    const corner = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const position = stage.findOne<import('konva').default.Transformer>('Transformer')!.findOne('.bottom-right')!.getAbsolutePosition();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + position.x, y: container.top + position.y };
    });
    const transforming = () => page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      return Konva.isTransforming();
    });
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...corner, id: 1 }] });
    await expect.poll(transforming).toBe(true);
    for (let step = 1; step <= 5; step++) {
      await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: corner.x + step * 5, y: corner.y + step * 5, id: 1 }] });
    }
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchCancel', touchPoints: [] });
    await expect.poll(transforming).toBe(false);
    await expect.poll(async () => (await frame()).width).toBeGreaterThan(before.width);
    await undoButton(page).tap();
    await expect.poll(frame).toEqual(before);
    await selectionBar(page).getByRole('button', { name: 'Done', exact: true }).tap();
    const centre = await page.evaluate(async () => {
      const Konva = (window as unknown as Window & { Konva: typeof import('konva').default }).Konva;
      const stage = Konva.stages[0];
      const bounds = stage.findOne('.layer')!.getClientRect();
      const container = stage.container().getBoundingClientRect();
      return { x: container.left + bounds.x + bounds.width / 2, y: container.top + bounds.y + bounds.height / 2 };
    });
    await page.touchscreen.tap(centre.x, centre.y);
    await expect(page.getByRole('status', { name: 'Selected: Photo' })).toBeVisible();
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ ...centre, id: 2 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: centre.x + 24, y: centre.y + 18, id: 2 }] });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect.poll(frame).not.toEqual(before);
    await cdp.detach();
  });

  test('the Export page offers output settings and downloads a ZIP', async ({ page }) => {
    await createCarousel(page);

    await test.step('Export opens the full-screen dialog with output settings', async () => {
      await page.getByRole('button', { name: 'Export', exact: true }).tap();
      const exportDialog = page.getByRole('dialog', { name: 'Export', exact: true });
      await expect(exportDialog).toBeVisible();
      await expect(exportDialog.getByRole('button', { name: /^Export carousel/ })).toBeVisible();
      await expect(exportDialog.getByRole('radiogroup', { name: 'Image format', exact: true })).toBeVisible();
      await expect(exportDialog.getByRole('radiogroup', { name: 'Image resolution', exact: true })).toBeVisible();
      await exportDialog.getByRole('radio', { name: 'This slide', exact: true }).tap();
      await expect(exportDialog.getByRole('button', { name: /^Save this slide/ })).toBeVisible();
      await exportDialog.getByRole('radio', { name: 'All slides', exact: true }).tap();
      await expect(exportDialog.getByRole('button', { name: /^Preview on phone/ })).toBeVisible();
    });

    await test.step('Export carousel triggers a ZIP download and shows the done state', async () => {
      const exportDialog = page.getByRole('dialog', { name: 'Export', exact: true });
      const [download] = await Promise.all([
        page.waitForEvent('download'),
        exportDialog.getByRole('button', { name: /^Export carousel/ }).tap(),
      ]);
      expect(download.suggestedFilename()).toMatch(/\.zip$/);
      expect(await download.failure()).toBeNull();
      await expect(exportDialog.getByText('Your download is ready.', { exact: true })).toBeVisible();
      await exportDialog.getByRole('button', { name: 'Done', exact: true }).tap();
      await expect(exportDialog).toHaveCount(0);
    });
  });

  test('renaming in the Project sheet shows on the home list and reopens the project', async ({ page }) => {
    await createCarousel(page);

    await test.step('Rename the project in the Project sheet and verify backup controls live there', async () => {
      await page.getByRole('button', { name: /^Project settings:/ }).tap();
      const projectSheet = sheetRegion(page, 'Project');
      await expect(projectSheet).toBeVisible();
      await expect(projectSheet.getByRole('button', { name: 'Backup project', exact: true })).toBeVisible();
      await expect(projectSheet.getByRole('button', { name: 'Restore backup', exact: true })).toBeVisible();
      await page.getByLabel('Project name', { exact: true }).fill('Beach trip');
      await expect(page.getByRole('button', { name: 'Project settings: Beach trip', exact: true })).toBeVisible();
      // Slide sizes stay folded away until asked for.
      const square = projectSheet.getByRole('radio', { name: /^IG Square/ });
      await expect(square).toHaveCount(0);
      const size = projectSheet.getByRole('button', { name: /^Slide size/ });
      await size.tap();
      await square.tap();
      await expect(size).toContainText('1080 × 1080');
    });

    await test.step('The top bar leads back to the renamed project', async () => {
      await page.getByRole('button', { name: 'Projects', exact: true }).tap();
      await expect(page.getByRole('heading', { name: 'Recent projects' })).toBeVisible();
      await expect(page.getByRole('button', { name: 'Open Beach trip', exact: true })).toBeVisible();
    });

    await test.step('Tapping the project reopens the editor', async () => {
      await page.getByRole('button', { name: 'Open Beach trip', exact: true }).tap();
      await expect(page.getByRole('button', { name: 'Project settings: Beach trip', exact: true })).toBeVisible();
      await expect(dock(page)).toBeVisible();
    });
  });

  test('the phone preview fills the viewport with feed, profile, and fullscreen views', async ({ page }) => {
    await createCarousel(page);
    await page.getByRole('button', { name: 'Add slide', exact: true }).tap();

    const openPreview = async () => {
      await page.getByRole('button', { name: 'Export', exact: true }).tap();
      const exportDialog = page.getByRole('dialog', { name: 'Export', exact: true });
      await exportDialog.getByRole('button', { name: 'Preview on phone', exact: true }).tap();
      const preview = page.getByRole('dialog', { name: 'Phone preview', exact: true });
      await expect(preview).toBeVisible();
      return preview;
    };

    await test.step('Preview fills the screen edge to edge with viewport-width media and no device frame', async () => {
      const preview = await openPreview();
      await expect(preview.locator('.studio-preview-device')).toHaveCount(0);
      await expect(preview.getByRole('heading', { name: 'Posts', exact: true })).toBeVisible();

      const viewport = page.viewportSize()!;
      await expect.poll(async () => {
        const box = await preview.boundingBox();
        return box ? { x: Math.round(box.x), y: Math.round(box.y), w: Math.round(box.width), h: Math.round(box.height) } : null;
      }).toEqual({ x: 0, y: 0, w: viewport.width, h: viewport.height });

      await expect.poll(async () => {
        const media = await preview.locator('.mprev-carousel').boundingBox();
        return media ? Math.round(media.width) : 0;
      }).toBe(viewport.width);
    });

    await test.step('Bottom tabs switch between Home and Profile while other tabs stay inert', async () => {
      const preview = page.getByRole('dialog', { name: 'Phone preview', exact: true });
      const tabs = preview.getByRole('tablist', { name: 'Preview navigation', exact: true });
      await expect(tabs.getByRole('tab', { name: 'Home', exact: true })).toHaveAttribute('aria-selected', 'true');
      await expect(tabs.getByRole('tab', { name: 'Search', exact: true })).toHaveAttribute('aria-disabled', 'true');
      await expect(tabs.getByRole('tab', { name: 'Create', exact: true })).toHaveAttribute('aria-disabled', 'true');
      await expect(tabs.getByRole('tab', { name: 'Reels', exact: true })).toHaveAttribute('aria-disabled', 'true');

      await tabs.getByRole('tab', { name: 'Profile', exact: true }).tap();
      await expect(tabs.getByRole('tab', { name: 'Profile', exact: true })).toHaveAttribute('aria-selected', 'true');
      await expect(preview.locator('.mprev-grid')).toBeVisible();

      await tabs.getByRole('tab', { name: 'Home', exact: true }).tap();
      await expect(preview.getByRole('heading', { name: 'Posts', exact: true })).toBeVisible();
    });

    await test.step('Full screen enters and exits cleanly via the button and Escape', async () => {
      const preview = page.getByRole('dialog', { name: 'Phone preview', exact: true });
      await preview.getByRole('button', { name: 'Full screen', exact: true }).tap();
      await expect(preview.locator('.mprev-immersive')).toBeVisible();
      await expect(preview.getByRole('tablist', { name: 'Preview navigation', exact: true })).toHaveCount(0);
      await expect(preview.getByRole('button', { name: 'Exit full screen', exact: true })).toBeVisible();

      await preview.getByRole('button', { name: 'Exit full screen', exact: true }).tap();
      await expect(preview.getByRole('heading', { name: 'Posts', exact: true })).toBeVisible();

      // Re-enter full screen, then Escape exits full screen before a second Escape closes the dialog.
      await preview.getByRole('button', { name: 'Full screen', exact: true }).tap();
      await expect(preview.locator('.mprev-immersive')).toBeVisible();
      await page.keyboard.press('Escape');
      await expect(preview.getByRole('heading', { name: 'Posts', exact: true })).toBeVisible();
      await page.keyboard.press('Escape');
      await expect(preview).toHaveCount(0);
    });

    await test.step('Escape and the back button return to Export', async () => {
      const previewButton = page.getByRole('dialog', { name: 'Export', exact: true }).getByRole('button', { name: 'Preview on phone', exact: true });
      await expect(previewButton).toBeFocused();
      await previewButton.tap();
      const preview = page.getByRole('dialog', { name: 'Phone preview', exact: true });
      await preview.getByRole('button', { name: 'Close preview', exact: true }).tap();
      await expect(preview).toHaveCount(0);
      await expect(previewButton).toBeFocused();
    });
  });

  test('an empty first slide offers Add photos and Choose a grid without blocking the canvas', async ({ page }) => {
    await createCarousel(page);
    const quick = page.getByRole('group', { name: 'Start this slide' });
    await quick.getByRole('button', { name: 'Choose a grid' }).tap();
    await expect(sheetRegion(page, 'Grids')).toBeVisible();
    await expect(quick).toHaveCount(0);
    await dockTab(page, 'Grids').tap();
    await quick.getByRole('button', { name: 'Add photos' }).tap();
    await expect(sheetRegion(page, 'Photos')).toBeVisible();
    await dockTab(page, 'Photos').tap();
    await expect(quick).toBeVisible();
    // Only the buttons catch touches; the rest of the slide still belongs to the canvas.
    const underneath = await quick.evaluate((group) => {
      const box = group.querySelector('button')!.getBoundingClientRect();
      return !!document.elementFromPoint(box.left + box.width / 2, box.top - 40)?.closest('.konvajs-content');
    });
    expect(underneath).toBe(true);
    await addRectangle(page);
    await expect(quick).toHaveCount(0);
  });

  test('More stays open for repeated stacking and alignment', async ({ page }) => {
    await createCarousel(page);
    await addRectangle(page);
    for (let i = 0; i < 3; i++) await selectionBar(page).getByRole('button', { name: 'Duplicate', exact: true }).tap();
    await selectionBar(page).getByRole('button', { name: 'More actions' }).tap();
    const menu = page.getByRole('menu', { name: 'More actions' });
    const rank = () => page.evaluate(async () => {
      const [docs, sessions] = ['/src/editor/documentStore.ts', '/src/editor/sessionStore.ts'];
      const { doc } = (await import(docs)).useDocumentStore.getState();
      const session = (await import(sessions)).useEditorSession.getState();
      const id = session.selectedLayerIds[0];
      return { index: doc.slides[doc.slideOrder[0]].layerOrder.indexOf(id), x: doc.layers[id].x };
    });
    await expect(menu.getByRole('menuitem', { name: 'Bring to front' })).toBeDisabled();
    await menu.getByRole('menuitem', { name: 'Backward', exact: true }).tap();
    await menu.getByRole('menuitem', { name: 'Backward', exact: true }).tap();
    expect((await rank()).index).toBe(1);
    await menu.getByRole('menuitem', { name: 'Align left' }).tap();
    expect((await rank()).x).toBe(0);
    await expect(menu).toBeVisible();
    await page.touchscreen.tap(20, 140);
    await expect(menu).toHaveCount(0);
  });

  test('replacing a filled slide with a grid can be undone until the next edit', async ({ page }) => {
    await createCarousel(page);
    await addRectangle(page);
    await selectionBar(page).getByRole('button', { name: 'Done' }).tap();
    await dockTab(page, 'Grids').tap();
    const grids = sheetRegion(page, 'Grids');
    const pick = grids.getByTitle('Apply “2 × 2” grid', { exact: true });
    const toast = page.getByRole('status').filter({ hasText: '“2 × 2” replaced 1 layer.' });
    await pick.tap();
    await expect(pick).toHaveAttribute('aria-current', 'true');
    await toast.getByRole('button', { name: 'Undo' }).tap();
    await expect(toast).toHaveCount(0);
    await expect(pick).not.toHaveAttribute('aria-current', 'true');
    await pick.tap();
    await expect(toast).toBeVisible();
    await grids.getByRole('button', { name: /Edit this slide’s spacing/ }).tap();
    const gap = sheetRegion(page, 'Slide design').getByRole('slider', { name: 'Gap' });
    await gap.press('ArrowRight');
    await expect(toast).toHaveCount(0);
  });

  test('a phone on its side moves the slides into a column beside a taller canvas', async ({ page }) => {
    await page.setViewportSize({ width: 844, height: 390 });
    await createCarousel(page);
    for (let i = 0; i < 6; i++) await addSlideButton(page).tap();
    const strip = page.locator('.mobile-strip');
    const boxes = async () => ({ strip: (await strip.boundingBox())!, canvas: (await page.getByTestId('canvas-scroll').boundingBox())! });
    const { strip: column, canvas } = await boxes();
    expect(column.x).toBeGreaterThanOrEqual(canvas.x + canvas.width);
    expect(canvas.height).toBeGreaterThan(320);
    const active = page.getByRole('button', { name: 'Slide 7, selected. Tap for slide actions', exact: true });
    await expect(active).toBeInViewport({ ratio: 1 });
    await active.tap();
    const menu = page.getByRole('menu', { name: 'Slide actions' });
    await expect(menu).toBeInViewport({ ratio: 1 });
    const menuBox = (await menu.boundingBox())!;
    expect(menuBox.x + menuBox.width).toBeLessThanOrEqual(column.x);
    await menu.getByRole('menuitem', { name: 'Slide design' }).tap();
    await expect(sheetRegion(page, 'Slide design')).toBeVisible();
    await expect(strip).toBeHidden();
    await expect(page.getByRole('button', { name: 'Expand Slide design' })).toBeHidden();
  });

  test('a full sheet leaves room for the canvas and its handles', async ({ page }) => {
    await createCarousel(page);
    await addRectangle(page);
    await selectionBar(page).getByRole('button', { name: 'Edit', exact: true }).tap();
    await page.getByRole('button', { name: 'Expand Shape', exact: true }).tap();
    await expect(sheetRegion(page, 'Shape')).toHaveAttribute('data-detent', 'full');
    await expect.poll(async () => Math.round((await page.getByTestId('canvas-scroll').boundingBox())!.height)).toBeGreaterThanOrEqual(160);
  });

  test('the phone preview opens straight into immersive view in landscape and restores feed in portrait', async ({ page }) => {
    await createCarousel(page);
    await page.setViewportSize({ width: 852, height: 393 });

    await page.getByRole('button', { name: 'Export', exact: true }).tap();
    const exportDialog = page.getByRole('dialog', { name: 'Export', exact: true });
    await exportDialog.getByRole('button', { name: 'Preview on phone', exact: true }).tap();

    const preview = page.getByRole('dialog', { name: 'Phone preview', exact: true });
    await expect(preview).toBeVisible();
    await expect(preview.locator('.mprev-immersive')).toBeVisible();
    await expect(preview.getByRole('tablist', { name: 'Preview navigation', exact: true })).toHaveCount(0);
    await expect(preview.getByText('Rotate to portrait for the feed', { exact: true })).toBeVisible();

    await preview.getByRole('button', { name: 'Dismiss hint', exact: true }).tap();
    await expect(preview.getByText('Rotate to portrait for the feed', { exact: true })).toHaveCount(0);

    // Rotating back to portrait restores the feed layout.
    await page.setViewportSize({ width: 393, height: 852 });
    await expect(preview.getByRole('heading', { name: 'Posts', exact: true })).toBeVisible();
    await expect(preview.getByRole('tablist', { name: 'Preview navigation', exact: true })).toBeVisible();

    await preview.getByRole('button', { name: 'Close preview', exact: true }).tap();
    await expect(preview).toHaveCount(0);
  });
});

test.describe('desktop layout', () => {
  test.use({ viewport: { width: 1280, height: 800 }, isMobile: false, hasTouch: false });

  test('desktop landing page and editor render without the mobile dock', async ({ page }) => {

    await test.step('Desktop landing page, not the mobile home', async () => {
      await page.goto('/');
      await expect(page.getByRole('heading', { name: 'Recent projects' })).toBeVisible();
      await expect(page.getByRole('button', { name: 'Create carousel' })).toBeVisible();
      await expect(page.locator('.home-desktop')).toBeVisible();
      await expect(page.locator('.home-phone')).toHaveCount(0);
      // Desktop shares the phone's grid starters.
      await page.locator('.home-grid-options > summary').click();
      await expect(page.getByRole('region', { name: 'Grid layouts' })).toBeVisible();
    });

    await test.step('Desktop editor with the side tools, not the mobile dock', async () => {
      await page.getByRole('button', { name: 'Create carousel' }).click();
      await expect(page.getByTitle('Zoom out')).toBeVisible();
      await expect(page.getByRole('navigation', { name: 'Tools' })).toBeVisible();
      await expect(dock(page)).toHaveCount(0);
    });
  });
});
