import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { useAssets } from '@/store/assets';
import type { AssetMeta, ImageLayer, Layer, ShapeLayer, TextLayer } from '@/types';
import { GRID_TEMPLATES } from '@/lib/grids';
import { Inspector } from '@/components/Inspector';
import { BottomSheet } from './BottomSheet';
import { MobileInspector } from './MobileInspector';

// The export pipeline loads Konva's Node build; it is not exercised here.
vi.mock('@/lib/export', () => ({ exportInstagramCarousel: vi.fn(), exportSlide: vi.fn() }));

const base = { x: 10, y: 20, width: 300, height: 200, rotation: 0, opacity: 1, visible: true, locked: false } as const;
const photo: ImageLayer = { ...base, id: 'p', kind: 'image', name: 'Photo', assetId: null, cornerRadius: 0, cropOffsetX: 0, cropOffsetY: 0, cropScale: 1 };
const title: TextLayer = { ...base, id: 't', kind: 'text', name: 'Title', text: 'Hello', fontFamily: 'Inter', fontSize: 40, fontWeight: 600, italic: false, fill: '#ffffff', align: 'left', letterSpacing: 0, lineHeight: 1.2 };

function select(layer: Layer) {
  const doc = newDocument({ name: 'Test', width: 1000, height: 1000 });
  doc.layers = { [layer.id]: layer };
  doc.slides[doc.slideOrder[0]].layerOrder = [layer.id];
  useDocumentStore.setState({ doc, past: [], future: [], transaction: null, readOnlyError: null });
  useEditorSession.getState().selectSlide(doc.slideOrder[0]);
  useEditorSession.getState().selectLayers([layer.id]);
}

const openTab = (name: string) => fireEvent.click(screen.getByRole('tab', { name }));
const shape: ShapeLayer = { ...base, id: 's', kind: 'shape', name: 'Box', shape: 'rect', fill: '#ff0000', stroke: 'transparent', strokeWidth: 0, cornerRadius: 0 };
const headings = () => screen.getAllByRole('heading').map((item) => item.textContent);

beforeEach(() => {
  // jsdom has no canvas; the photo-shape glyphs just skip drawing.
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null);
  select(title);
});
afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

describe('MobileInspector', () => {
  it('edits the live grid and shuffles photos with no selected layer', () => {
    const editor = useDocumentStore.getState();
    editor.applyGrid(GRID_TEMPLATES[1], 10, 12);
    const slideId = editor.doc.slideOrder[0];
    const slide = () => useDocumentStore.getState().doc.slides[slideId];
    const [a, b] = slide().layerOrder;
    editor.assignPhotos(a, ['one', 'two']);
    render(<MobileInspector />);
    fireEvent.change(screen.getByRole('slider', { name: 'Gap' }), { target: { value: '27' } });
    fireEvent.change(screen.getByRole('slider', { name: 'Outer margin' }), { target: { value: '31' } });
    expect(slide().grid).toMatchObject({ gap: 27, margin: 31 });
    fireEvent.click(screen.getByRole('button', { name: 'Shuffle photos' }));
    expect(useDocumentStore.getState().doc.layers[a]).toMatchObject({ assetId: 'two', x: 31 });
    expect(useDocumentStore.getState().doc.layers[b]).toMatchObject({ assetId: 'one' });
  });

  it('clears the photo and keeps the frame', () => {
    select({ ...photo, assetId: 'filled' });
    render(<MobileInspector />);
    fireEvent.click(screen.getByRole('button', { name: 'Clear photo' }));
    expect(useDocumentStore.getState().doc.layers.p).toMatchObject(photo);
  });

  it('wraps the shared inspector in the touch container', () => {
    const { container } = render(<MobileInspector />);
    expect(container.firstElementChild).toHaveClass('mobile-inspector');
  });

  it('puts its tabs in the sheet’s header, where they can be tapped or dragged', () => {
    HTMLElement.prototype.setPointerCapture = vi.fn();
    const onDetentChange = vi.fn();
    render(<BottomSheet title="Text" detent="half" onDetentChange={onDetentChange} onClose={vi.fn()}><MobileInspector /></BottomSheet>);
    const tab = screen.getByRole('tab', { name: 'Color' });
    expect(screen.getByRole('heading', { name: 'Text' }).parentElement).toContainElement(tab);
    // A tap picks the tab and leaves the sheet's height alone.
    fireEvent.pointerDown(tab, { pointerId: 1, clientY: 300 });
    fireEvent.pointerUp(tab, { pointerId: 1, clientY: 301 });
    fireEvent.click(tab);
    expect(tab).toHaveAttribute('aria-selected', 'true');
    expect(headings()).toContain('Fill');
    expect(onDetentChange).not.toHaveBeenCalled();
    fireEvent.pointerDown(tab, { pointerId: 1, clientY: 300 });
    fireEvent.pointerMove(tab, { pointerId: 1, clientY: 200 });
    fireEvent.pointerUp(tab, { pointerId: 1, clientY: 200 });
    expect(onDetentChange).toHaveBeenCalledExactlyOnceWith('full');
  });

  it('splits each kind’s sections over its own tabs', () => {
    const tabs = () => screen.getAllByRole('tab').map((item) => item.textContent);
    const sections = (layer: Layer) => {
      select(layer);
      const view = render(<MobileInspector />);
      const found = tabs().map((name) => { openTab(name!); return [name, headings()]; });
      view.unmount();
      return found;
    };
    expect(sections({ ...photo, assetId: 'filled' })).toEqual([['Crop', ['Crop']], ['Shape', ['Shape']], ['Effects', ['Border', 'Shadow']], ['Layout', ['Position & size', 'Arrange']]]);
    expect(sections(title)).toEqual([['Text', ['Typography', 'Spacing', 'Content']], ['Color', ['Fill']], ['Effects', ['Outline', 'Highlight', 'Shadow']], ['Layout', ['Position & size', 'Arrange']]]);
    expect(sections(shape)).toEqual([['Style', ['Rectangle']], ['Effects', ['Shadow']], ['Layout', ['Position & size', 'Arrange']]]);
  });

  it('shows a video’s clip in the Crop tab, with the way into the trimmer', () => {
    useAssets.setState({ assets: [{ id: 'video', name: 'clip.mp4', mediaKind: 'video', duration: 12 } as AssetMeta] });
    select({ ...photo, assetId: 'video', trim: { start: 5, end: 8 } });
    render(<MobileInspector />);
    expect(headings()).toEqual(['Crop', 'Clip']);
    fireEvent.click(screen.getByRole('button', { name: 'Trim video…' }));
    expect(useEditorSession.getState().overlay).toBe('trim');
    fireEvent.click(screen.getByRole('button', { name: 'Use full video' }));
    expect(useDocumentStore.getState().doc.layers.p).not.toHaveProperty('trim');
    openTab('Effects');
    expect(headings()).not.toContain('Clip');
    useEditorSession.getState().setOverlay(null);
    useAssets.setState({ assets: [] });
  });

  it('keeps a shared tab open when another kind of layer is picked', () => {
    const doc = newDocument({ name: 'Test', width: 1000, height: 1000 });
    doc.layers = { p: photo, t: title };
    doc.slides[doc.slideOrder[0]].layerOrder = ['p', 't'];
    useDocumentStore.setState({ doc });
    useEditorSession.getState().selectLayers(['p']);
    render(<MobileInspector />);
    openTab('Layout');
    act(() => useEditorSession.getState().selectLayers(['t']));
    expect(screen.getByRole('tab', { name: 'Layout' })).toHaveAttribute('aria-selected', 'true');
    act(() => useEditorSession.getState().selectLayers(['p', 't']));
    expect(screen.getAllByRole('tab').map((item) => item.textContent)).toEqual(['Arrange', 'Layout']);
  });

  it('renames, locks and hides from the Layout tab, leaving duplicate and delete to the selection bar', () => {
    render(<MobileInspector />);
    expect(screen.queryByRole('textbox', { name: 'Layer name' })).toBeNull();
    openTab('Layout');
    const layer = () => useDocumentStore.getState().doc.layers.t;
    const name = () => screen.getByRole('textbox', { name: 'Layer name' });
    fireEvent.change(name(), { target: { value: 'Discarded' } });
    fireEvent.keyDown(name(), { key: 'Escape' });
    expect(layer().name).toBe('Title');
    fireEvent.change(name(), { target: { value: '  Cover line ' } });
    fireEvent.blur(name());
    expect(layer().name).toBe('Cover line');
    fireEvent.click(screen.getByRole('button', { name: 'Lock layer' }));
    fireEvent.click(screen.getByRole('button', { name: 'Hide layer' }));
    expect(layer()).toMatchObject({ locked: true, visible: false });
    expect(screen.queryByRole('button', { name: /duplicate|delete/i })).toBeNull();
  });

  it('keeps a typed name when the selection changes before the field blurs', () => {
    render(<MobileInspector />);
    openTab('Layout');
    fireEvent.change(screen.getByRole('textbox', { name: 'Layer name' }), { target: { value: 'Kept' } });
    act(() => useEditorSession.getState().selectLayers([]));
    expect(useDocumentStore.getState().doc.layers.t.name).toBe('Kept');
  });

  it('offers a grid from Slide design when the slide has none', () => {
    useEditorSession.getState().selectLayers([]);
    const onChooseGrid = vi.fn();
    render(<MobileInspector onChooseGrid={onChooseGrid} />);
    expect(headings()).toEqual(['Photo grid']);
    fireEvent.click(screen.getByRole('button', { name: 'Choose a grid' }));
    expect(onChooseGrid).toHaveBeenCalledOnce();
  });

  it('edits a text layer’s content', () => {
    render(<MobileInspector />);
    fireEvent.change(screen.getByLabelText('Text content'), { target: { value: 'Summer 24' } });
    expect((useDocumentStore.getState().doc.layers.t as TextLayer).text).toBe('Summer 24');
  });

  it('keeps rotation in [-180, 180) when turning by 90°', () => {
    const rotation = () => useDocumentStore.getState().doc.layers.t.rotation;
    const view = render(<MobileInspector />);
    openTab('Layout');
    fireEvent.click(screen.getByRole('button', { name: 'Rotate 90° right' }));
    expect(rotation()).toBe(90);
    fireEvent.click(screen.getByRole('button', { name: 'Rotate 90° right' }));
    expect(rotation()).toBe(-180);
    fireEvent.click(screen.getByRole('button', { name: 'Rotate 90° left' }));
    expect(rotation()).toBe(90);
    view.unmount();

    select({ ...title, rotation: 180 });
    render(<MobileInspector />);
    openTab('Layout');
    fireEvent.click(screen.getByRole('button', { name: 'Rotate 90° right' }));
    expect(rotation()).toBe(-90);
  });

  it('adds quick rotate buttons that the desktop inspector does not have', () => {
    const view = render(<MobileInspector />);
    openTab('Layout');
    expect(screen.getByRole('button', { name: 'Rotate 90° right' })).toBeInTheDocument();
    view.unmount();
    render(<Inspector onShowLayers={vi.fn()} />);
    expect(screen.queryByRole('button', { name: 'Rotate 90° right' })).toBeNull();
  });

  it('hides the side-panel Replace link unless the shell provides a picker', () => {
    select(photo);
    const view = render(<MobileInspector />);
    expect(screen.queryByRole('button', { name: 'Choose photo' })).toBeNull();
    view.unmount();
    const onReplacePhoto = vi.fn();
    render(<MobileInspector onReplacePhoto={onReplacePhoto} />);
    fireEvent.click(screen.getByRole('button', { name: 'Choose photo' }));
    expect(onReplacePhoto).toHaveBeenCalledTimes(1);
  });

  it('keeps the desktop Replace link opening the side panel', () => {
    select(photo);
    useEditorSession.getState().setLeftPanel('text');
    render(<Inspector onShowLayers={vi.fn()} />);
    fireEvent.click(screen.getByRole('button', { name: 'Choose photo' }));
    expect(useEditorSession.getState().leftPanel).toBe('photos');
  });
});
