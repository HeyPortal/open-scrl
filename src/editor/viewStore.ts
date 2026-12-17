import { create } from 'zustand';
import { useEditorSession } from './sessionStore';

/** View-only editor state that isn't part of the document or selection. */
interface ViewState {
  previewOpen: boolean;
  wideMode: boolean;
  isUserZoomed: boolean;
  /** Explicit view commands recenter even when the numerical zoom is unchanged. */
  zoomRequest: number;
  setPreviewOpen: (open: boolean) => void;
  setWideMode: (on: boolean) => void;
  resetToFit: () => void;
  setUserZoom: (zoom: number, anchored?: boolean) => void;
}

export const useEditorView = create<ViewState>((set, get) => ({
  previewOpen: false,
  wideMode: false,
  isUserZoomed: false,
  zoomRequest: 0,
  setPreviewOpen: (previewOpen) => set({ previewOpen }),
  setWideMode: (wideMode) => set((s) => ({ wideMode, isUserZoomed: false, zoomRequest: s.zoomRequest + 1 })),
  resetToFit: () => {
    get().setWideMode(false);
    const session = useEditorSession.getState();
    session.setZoom(session.fitZoom);
  },
  setUserZoom: (zoom, anchored = false) => {
    set((s) => ({ isUserZoomed: true, wideMode: false, zoomRequest: s.zoomRequest + (anchored ? 0 : 1) }));
    useEditorSession.getState().setZoom(zoom);
  },
}));
