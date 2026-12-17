import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { GRID_TEMPLATES, layoutGrid, linkedMax } from '@/lib/grids';
import { getLiveGrid } from '@/core/document/grid';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { useEditorView } from '@/editor/viewStore';
import { useToasts } from '@/store/toasts';
import { TemplatesPanel } from './TemplatesPanel';

// The real module pulls in Konva, which needs a native canvas that jsdom doesn't have.
vi.mock('@/app/actions', () => ({ isMac: false }));

const landscape = { width: 1080, height: 566 };
const fourStack = GRID_TEMPLATES.find((t) => t.id === 'four-stack')!;

afterEach(cleanup);

beforeEach(() => {
  const doc = newDocument();
  useDocumentStore.setState({ doc: { ...doc, format: { ...doc.format, ...landscape } }, past: [], future: [], transaction: null, selectedSlideId: '' });
  useEditorSession.setState({ selectedSlideId: '', gridLinked: false });
});

describe('TemplatesPanel with linked spacing', () => {
  it('snaps a grid that already exists when linking is switched on', () => {
    useDocumentStore.getState().applyGrid(fourStack, 120, 0);
    render(<TemplatesPanel />);

    fireEvent.click(screen.getByRole('button', { name: /link gap and outer margin/i }));

    const { doc } = useDocumentStore.getState();
    expect(getLiveGrid(doc, doc.slideOrder[0])!.grid).toMatchObject({ gap: 100, margin: 100 });
  });

  it('stores a gap and margin the inspector can show when the template cannot fit the linked value', () => {
    render(<TemplatesPanel />);
    fireEvent.change(screen.getByLabelText(/gap between photos/i), { target: { value: '120' } });
    fireEvent.click(screen.getByRole('button', { name: /link gap and outer margin/i }));
    // 120 px of gap and margin does not fit four stacked rows on a 566 px tall slide; the most that does is 100.
    expect(linkedMax(fourStack, landscape)).toBe(100);

    fireEvent.click(screen.getByTitle('Apply “4 stack” grid'));

    const { doc } = useDocumentStore.getState();
    const live = getLiveGrid(doc, doc.slideOrder[0])!;
    expect(live.grid).toMatchObject({ gap: 100, margin: 100 });
    const cells = layoutGrid(fourStack, landscape, 100, 100);
    live.grid.slotIds.forEach((id, i) => expect(doc.layers[id]).toMatchObject({ y: cells[i].y, height: cells[i].h }));
  });
});

describe('TemplatesPanel on a phone', () => {
  const photoIds = () => { const { doc } = useDocumentStore.getState(); return doc.slides[doc.slideOrder[0]].layerOrder; };
  beforeEach(() => {
    useToasts.setState({ toasts: [] });
    useEditorSession.setState({ overlay: null });
    useEditorView.setState({ previewOpen: false });
  });

  it('marks the slide’s grid and links to its live spacing', () => {
    useDocumentStore.getState().applyGrid(fourStack, 10, 10);
    const onEditSpacing = vi.fn();
    render(<TemplatesPanel layout="sheet" onEditSpacing={onEditSpacing} />);
    expect(screen.getByTitle('Apply “4 stack” grid')).toHaveAttribute('aria-current', 'true');
    fireEvent.click(screen.getByRole('button', { name: /Edit this slide’s spacing/ }));
    expect(onEditSpacing).toHaveBeenCalledOnce();
  });

  it('offers Undo only when a grid replaces something, and only while it is the latest edit', () => {
    render(<TemplatesPanel layout="sheet" />);
    const pick = () => fireEvent.click(screen.getByTitle('Apply “4 stack” grid'));
    pick();
    expect(useToasts.getState().toasts).toHaveLength(0);
    const [first] = photoIds();
    useDocumentStore.getState().assignPhoto(first, 'photo');
    pick();
    expect(photoIds()).not.toContain(first);
    useToasts.getState().toasts[0].action!.run();
    expect(useDocumentStore.getState().doc.layers[first]).toMatchObject({ assetId: 'photo' });

    pick();
    useDocumentStore.getState().setDocName('Later edit');
    expect(useToasts.getState().toasts).toHaveLength(0);
    expect(photoIds()).not.toContain(first);
  });

  it('dismisses and refuses Grid Undo during an active spacing transaction or modal overlay', () => {
    render(<TemplatesPanel layout="sheet" />);
    const pick = () => fireEvent.click(screen.getByTitle('Apply “4 stack” grid'));
    pick();
    const [first] = photoIds();
    useDocumentStore.getState().assignPhoto(first, 'photo');

    // Starting a transaction must dismiss the toast and block stale Undo execution.
    pick();
    const undoDuringTx = useToasts.getState().toasts[0].action!.run;
    const txId = useDocumentStore.getState().beginTransaction('Adjust grid spacing');
    useDocumentStore.getState().setSlideGrid(useDocumentStore.getState().doc.slideOrder[0], { gap: 20 });
    expect(useToasts.getState().toasts).toHaveLength(0);
    undoDuringTx();
    useDocumentStore.getState().commitTransaction(txId);
    expect(() => useDocumentStore.getState().undo()).not.toThrow();

    // Opening Export or Preview must also dismiss and disable Grid Undo.
    useDocumentStore.getState().assignPhoto(photoIds()[0], 'photo');
    pick();
    const undoDuringExport = useToasts.getState().toasts[0].action!.run;
    useEditorSession.getState().setOverlay('export');
    expect(useToasts.getState().toasts).toHaveLength(0);
    undoDuringExport();
    expect(photoIds()).not.toContain(first);
    useEditorSession.getState().setOverlay(null);

    useDocumentStore.getState().assignPhoto(photoIds()[0], 'photo');
    pick();
    const undoDuringPreview = useToasts.getState().toasts[0].action!.run;
    useEditorView.getState().setPreviewOpen(true);
    expect(useToasts.getState().toasts).toHaveLength(0);
    undoDuringPreview();
    expect(useDocumentStore.getState().doc.layers[photoIds()[0]]).toMatchObject({ assetId: null });
  });
});
