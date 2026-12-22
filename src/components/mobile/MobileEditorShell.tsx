import { EditorShellServices } from '@/app/shells/shared/EditorShellServices';
import { useEditorShellEvents, useStageMeasurement } from '@/app/shells/shared/useEditorShell';
import { useEffect, useLayoutEffect, useState, type ReactNode } from 'react';
import { ImagePlus, LayoutGrid, ListChecks, Maximize, SlidersHorizontal, UnfoldHorizontal } from 'lucide-react';
import { Canvas } from '@/components/canvas/Canvas';
import { TemplatesPanel } from '@/components/panels/TemplatesPanel';
import { PhotosPanel } from '@/components/panels/PhotosPanel';
import { TextPanel } from '@/components/panels/TextPanel';
import { ShapesPanel } from '@/components/panels/ShapesPanel';
import { BackgroundPanel } from '@/components/panels/BackgroundPanel';
import { LayersPanel } from '@/components/LayersPanel';
import { useAssets } from '@/store/assets';
import { useEditor } from '@/store/editor';
import { useEditorView } from '@/editor/viewStore';
import { useEditorSession } from '@/editor/sessionStore';
import { BottomSheet, type SheetDetent } from './BottomSheet';
import { MobileDock, isDockTab } from './MobileDock';
import { MobileExportPanel } from './MobileExportPanel';
import { MobileInspector } from './MobileInspector';
import { MobileProjectPanel } from './MobileProjectPanel';
import { MobileSelectionBar } from './MobileSelectionBar';
import { MobileSlideStrip } from './MobileSlideStrip';
import { MobileTopBar } from './MobileTopBar';
import './mobile.css';
import { mobileHaptic } from '@/lib/mobileHaptics';
import { useBackLayer } from '@/lib/backStack';
import { goToProjects } from './editorActions';
import { useMobileHaptics } from './useMobileHaptics';

type Sheet = null | 'photos' | 'grids' | 'text' | 'shapes' | 'canvas' | 'layers' | 'inspect' | 'slide' | 'project';

const SHEET_TITLES: Record<Exclude<Sheet, null | 'inspect'>, string> = {
  photos: 'Photos',
  grids: 'Grids',
  text: 'Text',
  shapes: 'Shapes',
  canvas: 'Canvas',
  layers: 'Layers',
  slide: 'Slide design',
  project: 'Project',
};

/** Title for the inspector sheet: the layer's kind, or how many are selected. */
function useInspectTitle(ids: string[]) {
  return useEditor((s) => {
    if (ids.length !== 1) return `${ids.length} layers`;
    const kind = s.doc.layers[ids[0]]?.kind;
    return kind === 'image' ? 'Photo' : kind === 'text' ? 'Text' : kind === 'shape' ? 'Shape' : 'Layer';
  });
}

function SlideCounter() {
  const selected = useEditorSession((s) => s.selectedSlideId);
  const position = useEditor((s) => Math.max(0, s.doc.slideOrder.indexOf(selected)));
  const count = useEditor((s) => s.doc.slideOrder.length);
  return (
    <div
      role="status"
      aria-label={`Slide ${position + 1} of ${count}`}
      className="pointer-events-none absolute inset-x-0 bottom-3 flex justify-center"
    >
      <span className="rounded-full bg-black/60 px-3 py-1 text-[12px] font-semibold tabular-nums text-white ring-1 ring-inset ring-white/10">
        {position + 1} / {count}
      </span>
    </div>
  );
}

/** Shown whenever the canvas isn't at its normal fit, so there is always a one-tap way back. */
function ViewPill({ wide, showWide }: { wide: boolean; showWide: boolean }) {
  const { resetToFit, setWideMode } = useEditorView.getState();
  return (
    <div className="mobile-view-pill" role="group" aria-label="Canvas view">
      <button type="button" aria-label="Zoom to fit" onClick={() => { mobileHaptic('selection'); resetToFit(); }}>
        <Maximize size={15} aria-hidden /> Fit
      </button>
      {showWide && (
        <button type="button" aria-label="Wide view" aria-pressed={wide} onClick={() => { mobileHaptic('selection'); setWideMode(!wide); }}>
          <UnfoldHorizontal size={15} aria-hidden /> Wide
        </button>
      )}
    </div>
  );
}

/** First steps over a brand-new blank slide. Only the buttons take touches, so the canvas still pans and pulls. */
function QuickStart({ onPhotos, onGrids }: { onPhotos: () => void; onGrids: () => void }) {
  return (
    <div className="mobile-quickstart" role="group" aria-label="Start this slide">
      <button type="button" className="mobile-quickstart-primary" onClick={onPhotos}>
        <ImagePlus size={19} aria-hidden /> Add photos
      </button>
      <button type="button" onClick={onGrids}>
        <LayoutGrid size={19} aria-hidden /> Choose a grid
      </button>
    </div>
  );
}

/** Mobile editor: top bar, canvas, slide strip, tool dock and bottom sheets. */
export default function MobileEditorShell() {
  useMobileHaptics();
  const dragHandlers = useEditorShellEvents();
  const docId = useEditor((s) => s.doc.id);
  const overlay = useEditorSession((s) => s.overlay);
  const exportOpen = overlay === 'export';
  const importRequest = useEditorSession((s) => s.importRequest);
  const wide = useEditorView((s) => s.wideMode);
  const zoomed = useEditorView((s) => s.isUserZoomed);
  const previewOpen = useEditorView((s) => s.previewOpen);
  const blankProject = useEditor((s) => {
    if (s.doc.slideOrder.length !== 1) return false;
    const first = s.doc.slides[s.doc.slideOrder[0]];
    return first.layerOrder.length === 0 && first.background.kind === 'solid' && first.background.color.toLowerCase() === '#ffffff';
  });
  const selectedIds = useEditorSession((s) => s.selectedLayerIds);
  const hasSelection = selectedIds.length > 0;
  const inspectTitle = useInspectTitle(selectedIds);

  const [openSheet, setOpenSheet] = useState<Sheet>(null);
  const [detent, setDetent] = useState<SheetDetent>('half');
  const [multiSelect, setMultiSelect] = useState(false);
  const [photoFilters, setPhotoFilters] = useState(false);
  /** Photos was opened to change the selected photo, rather than from the dock to add more. */
  const [replacing, setReplacing] = useState(false);
  const hasPhotos = useAssets((s) => s.assets.length > 0);
  const filtering = useEditorSession((s) => s.mediaShapes.length > 0);
  // Slide design can temporarily inspect a picked layer. Standalone layer inspection ends on deselection.
  const sheet: Sheet = openSheet === 'inspect' && !hasSelection ? null
    : openSheet === 'slide' && hasSelection ? 'inspect' : openSheet;

  useLayoutEffect(() => {
    if (importRequest) { setOpenSheet('photos'); setReplacing(false); setMultiSelect(false); }
  }, [importRequest]);

  // Opening Photos with a filter on shows the controls, so missing photos are explained. After that it's up to the button.
  useLayoutEffect(() => {
    if (sheet === 'photos') setPhotoFilters(useEditorSession.getState().mediaShapes.length > 0);
  }, [sheet]);

  useEffect(() => {
    if (openSheet === 'inspect' && !hasSelection) setOpenSheet(null);
  }, [openSheet, hasSelection]);

  const open = (next: Exclude<Sheet, null>) => {
    if (next === 'slide') useEditorSession.getState().selectLayer(null);
    if (next !== sheet) mobileHaptic('selection');
    if (next !== sheet) setDetent('half');
    if (next !== 'layers') setMultiSelect(false);
    setReplacing(false);
    setOpenSheet(next);
  };
  const openReplace = () => { open('photos'); setReplacing(true); };
  const close = () => {
    if (sheet) mobileHaptic('selection');
    setMultiSelect(false);
    setOpenSheet(null);
  };
  // New text and shapes need the whole canvas to be typed in and placed.
  const showCanvas = () => setOpenSheet(null);
  // Not from Layers, Slide design or properties: there a tap picks a layer to look at.
  const onEmptyFrameTap = () => { if (!sheet || (isDockTab(sheet) && sheet !== 'layers')) open('photos'); };

  // From the bottom up: what the phone's Back button closes first is the last one opened.
  useBackLayer(true, goToProjects);
  useBackLayer(sheet !== null, close);
  useBackLayer(overlay !== null, () => useEditorSession.getState().setOverlay(null));
  useBackLayer(previewOpen, () => useEditorView.getState().setPreviewOpen(false));

  const bottomSheet = sheet;
  const { stageRef, size, measure } = useStageMeasurement();
  // Sheets, detents, and the selection bar change the canvas height. Measure before paint
  // so the first tap after closing or resizing a sheet uses the visible layer positions.
  useLayoutEffect(measure, [measure, bottomSheet, detent, hasSelection, multiSelect]);

  const toolSheet = isDockTab(bottomSheet);
  const showSelection = hasSelection && (!toolSheet || (sheet === 'layers' && multiSelect));
  const title = bottomSheet === 'inspect' ? inspectTitle : bottomSheet ? SHEET_TITLES[bottomSheet] : '';

  let body: ReactNode = null;
  if (bottomSheet === 'photos') body = <PhotosPanel layout="sheet" showFilters={photoFilters} replacing={replacing} />;
  else if (bottomSheet === 'grids') body = <TemplatesPanel layout="sheet" onEditSpacing={() => open('slide')} />;
  else if (bottomSheet === 'text') body = <TextPanel layout="sheet" onAdded={showCanvas} />;
  else if (bottomSheet === 'shapes') body = <ShapesPanel layout="sheet" onAdded={showCanvas} />;
  else if (bottomSheet === 'canvas') body = <BackgroundPanel layout="sheet" />;
  else if (bottomSheet === 'layers') body = <LayersPanel layout="sheet" additive={multiSelect} onEditLayer={() => open('inspect')} />;
  else if (bottomSheet === 'inspect' || bottomSheet === 'slide') body = <MobileInspector onReplacePhoto={openReplace} onChooseGrid={() => open('grids')} />;
  else if (bottomSheet === 'project') body = <MobileProjectPanel onRestored={close} />;

  const headerAction = sheet === 'photos' && hasPhotos ? (
    <button
      type="button"
      aria-expanded={photoFilters}
      aria-label={filtering ? 'Sort and filter, filter on' : 'Sort and filter'}
      onClick={() => { mobileHaptic('selection'); setPhotoFilters((on) => !on); }}
      className={`sheet-action relative flex h-9 w-9 items-center justify-center rounded-full transition-colors ${photoFilters ? 'bg-accent-soft text-accent' : 'bg-bg-inset text-ink-dim active:bg-bg-hover'}`}
    >
      <SlidersHorizontal size={17} aria-hidden />
      {filtering && <span aria-hidden className="absolute -right-0.5 -top-0.5 h-2.5 w-2.5 rounded-full bg-accent ring-2 ring-bg-panel" />}
    </button>
  ) : sheet === 'layers' ? (
    <button
      type="button"
      aria-pressed={multiSelect}
      onPointerDown={(e) => e.stopPropagation()}
      onClick={() => { mobileHaptic('selection'); setMultiSelect((on) => !on); }}
      className={`sheet-action relative flex h-9 items-center gap-1.5 rounded-full px-3 text-[13px] font-medium transition-colors ${
        multiSelect ? 'bg-accent text-accent-ink' : 'bg-bg-inset text-ink-dim active:bg-bg-hover'
      }`}
    >
      <ListChecks size={16} aria-hidden /> Select
    </button>
  ) : undefined;

  return (
    <div
      className="mobile-root"
      {...dragHandlers}
    >
      <div className="contents" inert={exportOpen || previewOpen}>
        <MobileTopBar onOpenProject={() => open('project')} onOpenExport={() => { mobileHaptic('selection'); useEditorSession.getState().setOverlay('export'); }} />

        <div className="mobile-main">
          <div className="mobile-canvas-col">
            <div ref={stageRef} className="mobile-stage relative min-h-0 min-w-0 flex-1 overflow-hidden">
              <Canvas width={size.width} height={size.height} variant="mobile" onEmptyFrameTap={onEmptyFrameTap} />
              {blankProject && bottomSheet === null && !wide && !zoomed && <QuickStart onPhotos={() => open('photos')} onGrids={() => open('grids')} />}
              {(wide || zoomed) && <ViewPill wide={wide} showWide={bottomSheet === null} />}
              {/* Short stages (landscape) have no room below the slide for the counter. */}
              {bottomSheet === null && size.height >= 480 && <SlideCounter />}
            </div>
            <MobileSlideStrip onDesign={() => open('slide')} visible={bottomSheet === null} />
          </div>

          {bottomSheet && (
            <div className="mobile-sheet-slot">
              <BottomSheet title={title} view={bottomSheet} detent={detent} onDetentChange={(next) => { if (next !== detent) mobileHaptic('selection'); setDetent(next); }} onClose={close} headerAction={headerAction}>
                {body}
              </BottomSheet>
            </div>
          )}
        </div>

        {showSelection ? (
          <MobileSelectionBar onLayers={() => { open('layers'); setMultiSelect(true); }} onEdit={() => open('inspect')} onReplacePhoto={openReplace} />
        ) : (
          <MobileDock active={toolSheet ? bottomSheet : null} onSelect={(tab) => (tab === bottomSheet ? close() : open(tab))} />
        )}
      </div>
      <EditorShellServices mobileExport={<MobileExportPanel key={docId} onDone={() => useEditorSession.getState().setOverlay(null)} />} />
    </div>
  );
}
