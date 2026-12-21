import { create } from 'zustand';
import { MEDIA_SHAPES, type MediaShape, type MediaSort } from '@/lib/mediaLibrary';

export type LeftPanel = 'templates' | 'photos' | 'text' | 'shapes' | 'background' | 'export';
export type SaveStatus = 'saved' | 'pending' | 'saving';
export type Overlay = 'palette' | 'shortcuts' | 'export' | 'fonts' | 'trim' | null;

interface SessionState {
  selectedSlideId: string;
  selectedLayerId: string | null;
  selectedLayerIds: string[];
  slideFocusRequest: number;
  textEditRequest: { layerId: string; projectId: string } | null;
  requestTextEdit: (layerId: string, projectId: string) => void;
  clearTextEditRequest: () => void;
  zoom: number;
  /** Zoom that fits one slide in the canvas viewport; published by the canvas. */
  fitZoom: number;
  scroll: { left: number; top: number };
  leftPanel: LeftPanel;
  leftPanelOpen: boolean;
  saveStatus: SaveStatus;
  overlay: Overlay;
  /** Pending picker requests are consumed together when the media panel mounts. */
  importRequest: number;
  /** Photo-grid gap and outer margin move together. UI-only; not saved in the project. */
  gridLinked: boolean;
  selectSlide: (id: string) => void;
  focusSlide: (id: string) => void;
  selectLayer: (id: string | null) => void;
  selectLayers: (ids: string[], primaryId?: string | null) => void;
  resetSelection: (slideId?: string) => void;
  setZoom: (zoom: number) => void;
  setFitZoom: (zoom: number) => void;
  setScroll: (scroll: { left: number; top: number }) => void;
  setLeftPanel: (panel: LeftPanel) => void;
  setLeftPanelOpen: (open: boolean) => void;
  setSaveStatus: (status: SaveStatus) => void;
  setOverlay: (overlay: Overlay) => void;
  requestImport: () => void;
  setGridLinked: (linked: boolean) => void;
  /** How the media library is ordered and filtered. Display-only; never saved, never an edit. */
  mediaSort: MediaSort;
  mediaShapes: MediaShape[];
  setMediaSort: (sort: MediaSort) => void;
  toggleMediaShape: (shape: MediaShape) => void;
  clearMediaFilters: () => void;
}

export const MIN_ZOOM = 0.05;
export const MAX_ZOOM = 4;
const clampZoom = (zoom: number) => Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, zoom));

export const useEditorSession = create<SessionState>((set) => ({
  selectedSlideId: '',
  selectedLayerId: null,
  selectedLayerIds: [],
  slideFocusRequest: 0,
  textEditRequest: null,
  requestTextEdit: (layerId, projectId) => set((state) => ({
    textEditRequest: state.selectedLayerId === layerId && state.selectedLayerIds.length === 1 ? { layerId, projectId } : null,
  })),
  clearTextEditRequest: () => set({ textEditRequest: null }),
  zoom: 0.5,
  fitZoom: 0.5,
  scroll: { left: 0, top: 0 },
  leftPanel: 'photos',
  leftPanelOpen: true,
  saveStatus: 'saved',
  overlay: null,
  importRequest: 0,
  gridLinked: false,
  mediaSort: 'none',
  mediaShapes: [],
  selectSlide: (selectedSlideId) => set({ selectedSlideId, textEditRequest: null, selectedLayerId: null, selectedLayerIds: [] }),
  focusSlide: (selectedSlideId) => set((state) => ({
    selectedSlideId,
    selectedLayerId: null,
    selectedLayerIds: [],
    textEditRequest: null,
    slideFocusRequest: state.slideFocusRequest + 1,
  })),
  selectLayer: (selectedLayerId) => set({ selectedLayerId, textEditRequest: null, selectedLayerIds: selectedLayerId === null ? [] : [selectedLayerId] }),
  selectLayers: (ids, primaryId) => {
    const selectedLayerIds = [...new Set(ids)];
    const selectedLayerId = primaryId === null ? null : primaryId !== undefined && selectedLayerIds.includes(primaryId) ? primaryId : ids.at(-1) ?? null;
    set({ selectedLayerIds, selectedLayerId, textEditRequest: null });
  },
  resetSelection: (selectedSlideId = '') => set({ selectedSlideId, importRequest: 0, textEditRequest: null, selectedLayerId: null, selectedLayerIds: [] }),
  setZoom: (zoom) => set({ zoom: clampZoom(zoom) }),
  setFitZoom: (fitZoom) => set({ fitZoom: clampZoom(fitZoom) }),
  setScroll: (scroll) => set({ scroll }),
  setLeftPanel: (leftPanel) => set({ leftPanel, leftPanelOpen: true }),
  setLeftPanelOpen: (leftPanelOpen) => set({ leftPanelOpen }),
  setSaveStatus: (saveStatus) => set({ saveStatus }),
  setOverlay: (overlay) => set({ overlay }),
  requestImport: () => set((state) => ({ leftPanel: 'photos', leftPanelOpen: true, importRequest: state.importRequest + 1 })),
  setGridLinked: (gridLinked) => set({ gridLinked }),
  setMediaSort: (mediaSort) => set({ mediaSort }),
  // Kept in the canonical Square, Vertical, Horizontal order so equal selections compare equal.
  toggleMediaShape: (shape) => set((state) => ({
    mediaShapes: MEDIA_SHAPES.map((s) => s.id).filter((id) => id === shape ? !state.mediaShapes.includes(id) : state.mediaShapes.includes(id)),
  })),
  clearMediaFilters: () => set({ mediaShapes: [] }),
}));
