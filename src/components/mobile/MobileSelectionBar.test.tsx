import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react';
import { act } from 'react';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import type { ImageLayer, Layer, ShapeLayer, TextLayer } from '@/types';
import { MobileSelectionBar } from './MobileSelectionBar';
import { mobileHaptic } from '@/lib/mobileHaptics';

// The export pipeline loads Konva's Node build; it is not exercised here.
vi.mock('@/lib/export', () => ({ exportInstagramCarousel: vi.fn(), exportSlide: vi.fn() }));
vi.mock('@/lib/mobileHaptics', () => ({ mobileHaptic: vi.fn() }));

const base = { x: 0, y: 0, width: 100, height: 100, rotation: 0, opacity: 1, visible: true, locked: false } as const;
const photo = (id: string, assetId: string | null = 'asset'): ImageLayer => ({ ...base, id, kind: 'image', name: id, assetId, cornerRadius: 0, cropOffsetX: 0, cropOffsetY: 0, cropScale: 1 });
const text = (id: string): TextLayer => ({ ...base, id, kind: 'text', name: id, text: 'Hi', fontFamily: 'Inter', fontSize: 40, fontWeight: 600, italic: false, fill: '#ffffff', align: 'left', letterSpacing: 0, lineHeight: 1.2 });
const shape = (id: string): ShapeLayer => ({ ...base, id, kind: 'shape', name: id, shape: 'rect', fill: '#ff0000', stroke: 'transparent', strokeWidth: 0, cornerRadius: 0 });

function seed(layers: Layer[], selected: string[]) {
  const doc = newDocument({ name: 'Test', width: 1000, height: 1000 });
  doc.layers = Object.fromEntries(layers.map((l) => [l.id, l]));
  doc.slides[doc.slideOrder[0]].layerOrder = layers.map((l) => l.id);
  useDocumentStore.setState({ doc, past: [], future: [], transaction: null, readOnlyError: null });
  useEditorSession.getState().selectSlide(doc.slideOrder[0]);
  useEditorSession.getState().selectLayers(selected);
}

const bar = (props: Partial<Parameters<typeof MobileSelectionBar>[0]> = {}) =>
  render(<MobileSelectionBar onLayers={props.onLayers ?? vi.fn()} onEdit={props.onEdit ?? vi.fn()} onReplacePhoto={props.onReplacePhoto ?? vi.fn()} />);
const button = (name: RegExp | string) => screen.getByRole('button', { name });
const more = () => button('More actions');
/** Opens the More menu and returns the item, for actions that sit behind it. */
const moreItem = (name: string) => {
  if (!screen.queryByRole('menu', { name: 'More actions' })) fireEvent.click(more());
  return screen.getByRole('menuitem', { name });
};
const chooseMore = (name: string) => fireEvent.click(moreItem(name));

beforeEach(() => seed([photo('a'), text('b'), shape('c')], ['a']));
/** Names of the bar's own buttons, in order; More's sheet uses menu items. */
const barNames = () => screen.getAllByRole('button').map((item) => item.getAttribute('aria-label') ?? item.textContent);
const order = () => useDocumentStore.getState().doc.slides[useDocumentStore.getState().doc.slideOrder[0]].layerOrder;

afterEach(cleanup);

describe('MobileSelectionBar', () => {
  it('names a single layer by kind and offers Edit and Replace for a photo', () => {
    const onEdit = vi.fn();
    const onReplacePhoto = vi.fn();
    bar({ onEdit, onReplacePhoto });
    expect(screen.getByRole('status', { name: 'Selected: Photo' })).toBeInTheDocument();
    fireEvent.click(button('Edit'));
    fireEvent.click(button('Replace'));
    expect(onEdit).toHaveBeenCalledTimes(1);
    expect(onReplacePhoto).toHaveBeenCalledTimes(1);
  });

  it('offers to fill an empty photo frame', () => {
    seed([photo('a', null)], ['a']);
    bar();
    expect(button('Add photo')).toBeEnabled();
    expect(screen.queryByRole('button', { name: 'Replace' })).toBeNull();
  });

  it('hides Replace for text and shapes', () => {
    seed([photo('a'), text('b'), shape('c')], ['b']);
    const view = bar();
    expect(screen.getByRole('status', { name: 'Selected: Text' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /replace|add photo/i })).toBeNull();
    act(() => useEditorSession.getState().selectLayers(['c']));
    expect(screen.getByRole('status', { name: 'Selected: Shape' })).toBeInTheDocument();
    view.unmount();
  });

  it('disables Forward at the top of the stack and Backward at the bottom', () => {
    seed([photo('a'), text('b'), shape('c')], ['c']);
    bar();
    expect(moreItem('Forward')).toBeDisabled();
    expect(moreItem('Backward')).toBeEnabled();
    act(() => useEditorSession.getState().selectLayers(['a']));
    expect(moreItem('Forward')).toBeEnabled();
    expect(moreItem('Backward')).toBeDisabled();
  });

  it('clears the frame, retains selection for Layers and moves to both stack edges', () => {
    const onLayers = vi.fn();
    bar({ onLayers });
    chooseMore('Layers');
    expect(onLayers).toHaveBeenCalledOnce();
    expect(useEditorSession.getState().selectedLayerId).toBe('a');
    chooseMore('Clear photo');
    expect(useDocumentStore.getState().doc.layers.a).toMatchObject({ assetId: null, width: 100 });
    expect(moreItem('Send to back')).toBeDisabled();
    chooseMore('Bring to front');
    expect(moreItem('Bring to front')).toBeDisabled();
    chooseMore('Send to back');
    chooseMore('Hide');
    expect(useDocumentStore.getState().doc.layers.a.visible).toBe(false);
    chooseMore('Show');
    chooseMore('Select all');
    expect(useEditorSession.getState().selectedLayerIds).toEqual(['a', 'b', 'c']);
  });

  it('requests inline editing only for the selected text in this project', () => {
    seed([text('a'), text('b')], ['a']);
    bar();
    fireEvent.click(button('Edit text'));
    expect(useEditorSession.getState().textEditRequest).toEqual({ layerId: 'a', projectId: useDocumentStore.getState().doc.id });
    act(() => useEditorSession.getState().selectLayer('b'));
    expect(useEditorSession.getState().textEditRequest).toBeNull();
  });

  it('stays open while stacking step by step, and keeps focus inside at the edge', () => {
    bar();
    chooseMore('Forward');
    expect(order()).toEqual(['b', 'a', 'c']);
    const forward = screen.getByRole('menuitem', { name: 'Forward' });
    forward.focus();
    fireEvent.click(forward);
    expect(order()).toEqual(['b', 'c', 'a']);
    expect(forward).toBeDisabled();
    expect(screen.getByRole('menu', { name: 'More actions' })).toHaveFocus();
    fireEvent.click(screen.getByRole('menuitem', { name: 'Send to back' }));
    expect(order()).toEqual(['a', 'b', 'c']);
  });

  it('stays open while aligning, and disables alignment for a locked layer', () => {
    bar();
    chooseMore('Align right');
    fireEvent.click(screen.getByRole('menuitem', { name: 'Align bottom' }));
    expect(useDocumentStore.getState().doc.layers.a).toMatchObject({ x: 900, y: 900 });
    fireEvent.click(screen.getByRole('menuitem', { name: 'Align center' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'Align middle' }));
    expect(useDocumentStore.getState().doc.layers.a).toMatchObject({ x: 450, y: 450 });
    chooseMore('Lock');
    expect(screen.queryByRole('menu')).toBeNull();
    expect(moreItem('Align left')).toBeDisabled();
  });

  it('moves between its commands with the arrow keys', () => {
    bar();
    fireEvent.click(more());
    const menu = screen.getByRole('menu', { name: 'More actions' });
    fireEvent.keyDown(menu, { key: 'ArrowDown' });
    expect(screen.getByRole('menuitem', { name: 'Bring to front' })).toHaveFocus();
    fireEvent.keyDown(document.activeElement!, { key: 'End' });
    expect(screen.getByRole('menuitem', { name: 'Select all' })).toHaveFocus();
    fireEvent.keyDown(document.activeElement!, { key: 'ArrowDown' });
    expect(screen.getByRole('menuitem', { name: 'Bring to front' })).toHaveFocus();
  });

  it('toggles the lock and flips its label', () => {
    bar();
    chooseMore('Lock');
    expect(useDocumentStore.getState().doc.layers.a.locked).toBe(true);
    chooseMore('Unlock');
    expect(useDocumentStore.getState().doc.layers.a.locked).toBe(false);
  });

  it('duplicates and selects the copy', () => {
    seed([photo('a'), text('b'), shape('c')], ['c']);
    bar();
    fireEvent.click(button('Duplicate'));
    const { doc } = useDocumentStore.getState();
    expect(Object.keys(doc.layers)).toHaveLength(4);
    expect(useEditorSession.getState().selectedLayerIds).toHaveLength(1);
    expect(useEditorSession.getState().selectedLayerIds[0]).not.toBe('a');
  });

  it('only offers Group for several layers, then Ungroup once grouped', () => {
    const view = bar();
    expect(screen.queryByRole('button', { name: /group/i })).toBeNull();
    fireEvent.click(more());
    expect(screen.queryByRole('menuitem', { name: /group/i })).toBeNull();
    view.unmount();

    act(() => useEditorSession.getState().selectLayers(['a', 'b']));
    bar();
    expect(screen.getByRole('status', { name: 'Selected: 2 layers' })).toBeInTheDocument();
    expect(moreItem('Group')).toBeEnabled();
    expect(screen.queryByRole('menuitem', { name: 'Ungroup' })).toBeNull();
    fireEvent.click(button('Group'));
    const { layers } = useDocumentStore.getState().doc;
    expect(layers.a.groupId).toBeTruthy();
    expect(layers.a.groupId).toBe(layers.b.groupId);
    expect(screen.getByRole('status', { name: 'Selected: Group' })).toBeInTheDocument();
    expect(button('Ungroup')).toBeEnabled();
    expect(moreItem('Ungroup')).toBeEnabled();
    expect(screen.queryByRole('menuitem', { name: 'Group' })).toBeNull();
  });

  it('deletes the selection', () => {
    bar();
    fireEvent.click(button('Delete'));
    expect(useDocumentStore.getState().doc.layers.a).toBeUndefined();
    expect(useEditorSession.getState().selectedLayerIds).toEqual([]);
  });

  it('Done clears the selection', () => {
    bar();
    fireEvent.click(button('Done'));
    expect(useEditorSession.getState().selectedLayerIds).toEqual([]);
  });

  it('renders nothing without a selection', () => {
    seed([photo('a')], []);
    const { container } = bar();
    expect(container).toBeEmptyDOMElement();
  });

  it('gives every kind five fixed slots, with Delete fourth and More fifth', () => {
    const slots = (layers: Layer[], selected: string[]) => {
      seed(layers, selected);
      const view = bar();
      const names = barNames();
      view.unmount();
      return names;
    };
    const all = [photo('a'), text('b'), shape('c')];
    expect(slots(all, ['a'])).toEqual(['Edit', 'Replace', 'Duplicate', 'Delete', 'More actions', 'Done']);
    expect(slots([photo('a', null)], ['a'])).toEqual(['Add photo', 'Edit', 'Duplicate', 'Delete', 'More actions', 'Done']);
    expect(slots(all, ['b'])).toEqual(['Edit text', 'Style', 'Duplicate', 'Delete', 'More actions', 'Done']);
    expect(slots(all, ['c'])).toEqual(['Edit', 'Duplicate', 'Lock', 'Delete', 'More actions', 'Done']);
    expect(slots(all, ['a', 'b'])).toEqual(['Group', 'Edit', 'Duplicate', 'Delete', 'More actions', 'Done']);
  });

  it('opens the inspector from Style for text', () => {
    seed([text('a')], ['a']);
    const onEdit = vi.fn();
    bar({ onEdit });
    fireEvent.click(button('Style'));
    expect(onEdit).toHaveBeenCalledOnce();
  });

  it('lists stacking, alignment, then one-shot commands under More', () => {
    bar();
    expect(more()).toHaveAttribute('aria-haspopup', 'menu');
    expect(more()).toHaveAttribute('aria-expanded', 'false');
    fireEvent.click(more());
    expect(more()).toHaveAttribute('aria-expanded', 'true');
    const names = (group: HTMLElement) => within(group).getAllByRole('menuitem').map((item) => item.textContent || item.getAttribute('aria-label'));
    expect(names(screen.getByRole('group', { name: 'Stack' }))).toEqual(['Front', 'Forward', 'Backward', 'Back']);
    expect(names(screen.getByRole('group', { name: 'Align' }))).toEqual(['Align left', 'Align center', 'Align right', 'Align top', 'Align middle', 'Align bottom']);
    expect(names(screen.getByRole('menu')).slice(10)).toEqual(['Clear photo', 'Lock', 'Hide', 'Layers', 'Select all']);
  });

  it('closes More with Escape and returns focus to its button', () => {
    bar();
    more().focus();
    fireEvent.click(more());
    const menu = screen.getByRole('menu', { name: 'More actions' });
    expect(menu).toHaveFocus();
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(screen.queryByRole('menu')).toBeNull();
    expect(more()).toHaveFocus();
    expect(more()).toHaveAttribute('aria-expanded', 'false');
  });

  it('closes More on an outside tap, on a second tap of the button, and with the selection', () => {
    bar();
    fireEvent.click(more());
    expect(screen.getByRole('menu')).toBeInTheDocument();
    fireEvent.pointerDown(document.body);
    expect(screen.queryByRole('menu')).toBeNull();

    fireEvent.click(more());
    // The trigger's own tap is not an outside tap, so the click toggles the menu shut.
    fireEvent.pointerDown(more());
    fireEvent.click(more());
    expect(screen.queryByRole('menu')).toBeNull();

    fireEvent.click(more());
    act(() => useEditorSession.getState().selectLayers([]));
    expect(screen.queryByRole('menu')).toBeNull();
  });

  it('ticks when opening More and leaves command feedback to the mobile shell', () => {
    vi.mocked(mobileHaptic).mockClear();
    bar();
    fireEvent.click(more());
    expect(mobileHaptic).toHaveBeenCalledExactlyOnceWith('selection');
    vi.mocked(mobileHaptic).mockClear();
    fireEvent.click(screen.getByRole('menuitem', { name: 'Forward' }));
    expect(mobileHaptic).not.toHaveBeenCalled();
  });

  it('matches store stack edges for non-contiguous selections and grouped layers', () => {
    // Bottom and top layers selected in [a, b, c]: Forward/Backward cannot step, but Front/Back can gather them.
    seed([photo('a'), text('b'), shape('c')], ['a', 'c']);
    const view = bar();
    fireEvent.click(more());
    expect(screen.getByRole('menuitem', { name: 'Bring to front' })).toBeEnabled();
    expect(screen.getByRole('menuitem', { name: 'Forward' })).toBeDisabled();
    expect(screen.getByRole('menuitem', { name: 'Backward' })).toBeDisabled();
    expect(screen.getByRole('menuitem', { name: 'Send to back' })).toBeEnabled();
    view.unmount();

    // Selecting one member of a group expands to the whole group for stack boundary checks.
    const groupedA = { ...photo('a'), groupId: 'g1' };
    const groupedB = { ...text('b'), groupId: 'g1' };
    seed([groupedA, groupedB, shape('c')], ['b']);
    bar();
    fireEvent.click(more());
    expect(screen.getByRole('menuitem', { name: 'Backward' })).toBeDisabled();
    expect(screen.getByRole('menuitem', { name: 'Send to back' })).toBeDisabled();
    expect(screen.getByRole('menuitem', { name: 'Forward' })).toBeEnabled();
  });

  it('disables alignment when an unlocked layer belongs to a group with a locked sibling', () => {
    const unlocked = { ...photo('a'), groupId: 'g1', locked: false };
    const lockedSibling = { ...text('b'), groupId: 'g1', locked: true };
    seed([unlocked, lockedSibling], ['a']);
    bar();
    fireEvent.click(more());
    expect(screen.getByRole('menuitem', { name: 'Align left' })).toBeDisabled();
  });
});
