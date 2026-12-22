import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { useAssets } from '@/store/assets';
import { GRID_TEMPLATES } from '@/lib/grids';
import { PhotosPanel } from './PhotosPanel';

vi.mock('@/app/actions', () => ({ isMac: false }));
beforeEach(() => {
  const doc = newDocument();
  useDocumentStore.setState({ doc, activeProjectId: doc.id, past: [], future: [] });
  useEditorSession.getState().resetSelection(doc.slideOrder[0]);
  useAssets.setState({ projectId: doc.id, assets: [] });
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); });

it('consumes a queued picker request only once across remounts', () => {
  const pick = vi.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(() => undefined);
  useEditorSession.getState().requestImport();
  render(<PhotosPanel layout="sheet" />).unmount();
  render(<PhotosPanel layout="sheet" />);
  expect(pick).toHaveBeenCalledOnce();
});

it('fills only empty frames in the displayed order with explicit consent', () => {
  const store = useDocumentStore.getState();
  store.applyGrid(GRID_TEMPLATES.find((t) => t.count === 4)!, 16);
  const [first, second, third, fourth] = useDocumentStore.getState().doc.slides[store.doc.slideOrder[0]].layerOrder;
  store.assignPhoto(first, 'keep');
  useAssets.setState({ assets: ['a', 'b'].map((id) => ({
    id, name: id, width: 100, height: 100, mime: 'image/jpeg', size: 1, createdAt: 1, blobKey: id, thumbnailKey: id, hash: id,
  })), thumbs: { a: 'blob:a', b: 'blob:b' } });
  render(<PhotosPanel layout="sheet" />);
  expect(useDocumentStore.getState().doc.layers[second]).toMatchObject({ assetId: null });
  fireEvent.click(screen.getByRole('button', { name: 'Fill 2 empty frames' }));
  const { layers } = useDocumentStore.getState().doc;
  expect([first, second, third, fourth].map((id) => layers[id])).toMatchObject([
    { assetId: 'keep' }, { assetId: 'a' }, { assetId: 'b' }, { assetId: null },
  ]);
});

it('clears a plain import message on its own but keeps one that reports a problem', () => {
  library('a');
  vi.useFakeTimers();
  try {
    useAssets.setState({ importMessage: 'Imported 2 media files.' });
    render(<PhotosPanel layout="sheet" />);
    act(() => { vi.advanceTimersByTime(3000); });
    expect(useAssets.getState().importMessage).toBeNull();
    act(() => useAssets.setState({ importMessage: "Imported 1 media file. Couldn't decode broken.heic." }));
    act(() => { vi.advanceTimersByTime(10_000); });
    expect(useAssets.getState().importMessage).toContain("Couldn't decode");
  } finally {
    vi.useRealTimers();
  }
});

const library = (...ids: string[]) => useAssets.setState({
  assets: ids.map((id) => ({ id, name: id, width: 100, height: 100, mime: 'image/jpeg', size: 1, createdAt: 1, blobKey: id, thumbnailKey: id, hash: id })),
  thumbs: Object.fromEntries(ids.map((id) => [id, `blob:${id}`])),
});
const tap = (name: string) => fireEvent.click(screen.getByRole('button', { name }));
const photos = () => {
  const { doc } = useDocumentStore.getState();
  return doc.slides[doc.slideOrder[0]].layerOrder.map((id) => (doc.layers[id] as { assetId: string | null }).assetId);
};

it('adds one photo per tap on a phone, and replaces only when asked to', () => {
  library('a', 'b', 'c');
  const adding = render(<PhotosPanel layout="sheet" replacing={false} />);
  tap('a');
  tap('b');
  expect(photos()).toEqual(['a', 'b']);
  // Each lands beside the last instead of exactly on top of it.
  const { doc } = useDocumentStore.getState();
  const [first, second] = doc.slides[doc.slideOrder[0]].layerOrder.map((id) => doc.layers[id]);
  expect([second.x, second.y]).not.toEqual([first.x, first.y]);
  // Picking a photo on the canvas makes it the one to change.
  act(() => useEditorSession.getState().selectLayer(first.id));
  tap('c');
  expect(photos()).toEqual(['c', 'b']);
  adding.unmount();
  render(<PhotosPanel layout="sheet" replacing />);
  tap('a');
  tap('a');
  expect(photos()).toEqual(['a', 'b']);
  fireEvent.click(screen.getByRole('button', { name: 'Add new instead' }));
  tap('c');
  expect(photos()).toEqual(['a', 'b', 'c']);
});

it('adds to the slide when Photos is opened from the dock with a photo still selected', () => {
  library('a', 'b');
  useDocumentStore.getState().addImageLayer('a', { width: 100, height: 100 });
  render(<PhotosPanel layout="sheet" replacing={false} />);
  tap('b');
  expect(photos()).toEqual(['a', 'b']);
});

it('fills a grid one tap at a time, starting with its first empty frame', () => {
  library('a', 'b', 'c');
  const store = useDocumentStore.getState();
  store.applyGrid(GRID_TEMPLATES.find((t) => t.count === 3)!, 16);
  const frames = useDocumentStore.getState().doc.slides[store.doc.slideOrder[0]].layerOrder;
  render(<PhotosPanel layout="sheet" replacing={false} />);
  expect(useEditorSession.getState().selectedLayerId).toBe(frames[0]);
  // Starting in the middle goes on to the end and then back to the gap.
  act(() => useEditorSession.getState().selectLayer(frames[1]));
  tap('a');
  expect(useEditorSession.getState().selectedLayerId).toBe(frames[2]);
  tap('b');
  tap('c');
  expect(photos()).toEqual(['c', 'a', 'b']);
  // The slide is full, so the last frame stays selected and the next tap changes it.
  expect(useEditorSession.getState().selectedLayerId).toBe(frames[0]);
  expect(screen.getByText(/Tap a photo to replace/)).toBeInTheDocument();
});

it('puts photos imported on a phone into the frame that asked for them', async () => {
  library('old');
  const store = useDocumentStore.getState();
  store.applyGrid(GRID_TEMPLATES.find((t) => t.count === 3)!, 16);
  const imported = (...ids: string[]) => ids.map((id) => ({ id, name: id, width: 100, height: 100, mime: 'image/jpeg' }));
  const importFiles = vi.fn();
  useAssets.setState({ importFiles });
  render(<PhotosPanel layout="sheet" replacing={false} />);
  const pick = async (...ids: string[]) => {
    importFiles.mockResolvedValueOnce(imported(...ids));
    await act(async () => { fireEvent.change(screen.getByLabelText('Import media files'), { target: { files: ids.map((id) => new File(['x'], id)) } }); });
  };
  await pick('a');
  expect(photos()).toEqual(['a', null, null]);
  await pick('b', 'c', 'd');
  expect(photos()).toEqual(['a', 'b', 'c']);
  // Several photos can't all replace one, so they only join the library.
  await pick('e', 'f');
  expect(photos()).toEqual(['a', 'b', 'c']);
});
