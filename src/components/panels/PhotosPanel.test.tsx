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
  fireEvent.click(screen.getByRole('button', { name: /Fill empty frames/ }));
  const { layers } = useDocumentStore.getState().doc;
  expect([first, second, third, fourth].map((id) => layers[id])).toMatchObject([
    { assetId: 'keep' }, { assetId: 'a' }, { assetId: 'b' }, { assetId: null },
  ]);
});

it('clears a plain import message on its own but keeps one that reports a problem', () => {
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
