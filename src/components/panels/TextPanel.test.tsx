import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { TextPanel } from './TextPanel';

vi.mock('@/app/actions', () => ({ isMac: false }));
beforeEach(() => {
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null);
  const doc = newDocument();
  useDocumentStore.setState({ doc, activeProjectId: doc.id, past: [], future: [], transaction: null });
  useEditorSession.getState().resetSelection(doc.slideOrder[0]);
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); });

it('adds and styles a preset immediately in one undo step', () => {
  render(<TextPanel layout="sheet" />);
  fireEvent.click(screen.getByRole('button', { name: /Big headline/ }));
  const editor = useDocumentStore.getState();
  expect(editor.past).toHaveLength(1);
  expect(editor.transaction).toBeNull();
  expect(Object.values(editor.doc.layers)[0]).toMatchObject({ text: 'BIG IDEA', fontSize: 200, fontWeight: 800 });
  act(() => editor.undo());
  expect(useDocumentStore.getState().doc.layers).toEqual({});
});

it('targets the new text box for mobile editing and clears the request on project reset', () => {
  render(<TextPanel layout="sheet" />);
  fireEvent.click(screen.getByRole('button', { name: 'Add text box' }));
  const { doc, selectedLayerId } = useDocumentStore.getState();
  expect(useEditorSession.getState().textEditRequest).toEqual({ projectId: doc.id, layerId: selectedLayerId });
  act(() => useEditorSession.getState().resetSelection());
  expect(useEditorSession.getState().textEditRequest).toBeNull();
});

it('styles the selected text without touching its words', () => {
  render(<TextPanel layout="sheet" />);
  fireEvent.click(screen.getByRole('button', { name: 'Add text box' }));
  const id = useDocumentStore.getState().selectedLayerId!;
  act(() => useDocumentStore.getState().updateLayer(id, { text: 'My own words' }));
  fireEvent.click(screen.getByRole('button', { name: /Caption/ }));
  expect(Object.keys(useDocumentStore.getState().doc.layers)).toEqual([id]);
  expect(useDocumentStore.getState().doc.layers[id]).toMatchObject({ text: 'My own words', fontSize: 24, fontWeight: 400 });
});

it('opens a new preset for typing on a phone and reports it, but only selects it on a desktop', () => {
  const onAdded = vi.fn();
  const sheet = render(<TextPanel layout="sheet" onAdded={onAdded} />);
  fireEvent.click(screen.getByRole('button', { name: /Big headline/ }));
  expect(useEditorSession.getState().textEditRequest?.layerId).toBe(useDocumentStore.getState().selectedLayerId);
  expect(onAdded).toHaveBeenCalledOnce();
  sheet.unmount();
  act(() => useEditorSession.getState().selectLayer(null));
  render(<TextPanel />);
  fireEvent.click(screen.getByRole('button', { name: /Big headline/ }));
  expect(useEditorSession.getState().textEditRequest).toBeNull();
});
