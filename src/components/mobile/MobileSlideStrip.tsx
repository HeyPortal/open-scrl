import { memo, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { ChevronLeft, ChevronRight, Copy, MoreHorizontal, Play, SlidersHorizontal, Plus, Trash2, type LucideIcon } from 'lucide-react';
import { useEditor } from '@/store/editor';
import { useEditorSession } from '@/editor/sessionStore';
import { materializeSlides } from '@/core/document/selectors';
import { useAssets } from '@/store/assets';
import { isAnimatedMedia, slideHasAnimatedMedia } from '@/lib/media';
import { slideScene, type SlideScene } from '@/render/preview';
import type { Slide } from '@/types';
import { SlidePreviewImage } from '../SlidePreviewCanvas';
import { mobileHaptic } from '@/lib/mobileHaptics';
import { useBackLayer } from '@/lib/backStack';
import { useSlideDrag } from './useSlideDrag';

/** Tiles never shrink below a comfortable touch target, whatever the format's shape. */
const MIN_TILE = 44;
const LANDSCAPE_PHONE = '(orientation: landscape) and (max-height: 500px)';

/** True on a phone held on its side, where the strip becomes a column at the right of the canvas. */
function useLandscapePhone() {
  const [match, setMatch] = useState(() => !!window.matchMedia?.(LANDSCAPE_PHONE).matches);
  useEffect(() => {
    const query = window.matchMedia?.(LANDSCAPE_PHONE);
    if (!query) return;
    const update = () => setMatch(query.matches);
    update();
    query.addEventListener('change', update);
    return () => query.removeEventListener('change', update);
  }, []);
  return match;
}

interface SlideTileProps {
  slide: Slide;
  scene: SlideScene;
  index: number;
  active: boolean;
  lifted: boolean;
  animated: boolean;
  thumbW: number;
  thumbH: number;
  format: { width: number; height: number };
  onSelect: (slideId: string) => void;
}

const SlideTile = memo(function SlideTile({ slide, scene, index, active, lifted, animated, thumbW, thumbH, format, onSelect }: SlideTileProps) {
  return (
    <button
      type="button"
      data-slide-id={slide.id}
      onClick={() => onSelect(slide.id)}
      aria-label={`Slide ${index + 1}${animated ? ', animated' : ''}${active ? ', selected. Tap for slide actions' : ''}`}
      aria-current={active ? 'true' : undefined}
      className={`relative flex shrink-0 items-center justify-center overflow-hidden rounded-lg transition-shadow duration-150 ${lifted ? 'opacity-35' : ''} ${
        active ? 'shadow-[0_0_0_2px_rgb(var(--c-accent))]' : 'shadow-[0_0_0_1px_rgb(var(--c-line-strong)/var(--c-line-strong-alpha))]'
      }`}
      style={{ width: Math.max(thumbW, MIN_TILE), height: Math.max(thumbH, MIN_TILE) }}
    >
      <SlidePreviewImage scene={scene} format={format} width={thumbW} height={thumbH} delay={150} />
      {animated && <span className="mobile-slide-mark mobile-slide-play" aria-hidden><Play size={9} fill="currentColor" /></span>}
      <span className="mobile-slide-number" aria-hidden>{index + 1}</span>
      {active && <span className="mobile-slide-mark mobile-slide-more" aria-hidden><MoreHorizontal size={12} strokeWidth={2.5} /></span>}
    </button>
  );
});

function ActionButton({ label, Icon, onClick, disabled, danger }: { label: string; Icon: LucideIcon; onClick: () => void; disabled?: boolean; danger?: boolean }) {
  return (
    <button
      type="button"
      role="menuitem"
      disabled={disabled}
      onClick={onClick}
      className={`flex h-14 w-[68px] min-w-0 flex-col items-center justify-center gap-1 whitespace-nowrap rounded-control text-[11px] font-medium transition-colors active:bg-bg-hover disabled:pointer-events-none disabled:opacity-35 ${
        danger ? 'text-danger' : 'text-ink'
      }`}
    >
      <Icon size={19} aria-hidden />
      {label}
    </button>
  );
}

/**
 * Slide thumbnails: a row under the canvas, or a column beside it in landscape. Tapping the selected one opens its
 * actions, and holding any of them picks it up to be dragged to a new place.
 */
export function MobileSlideStrip({ visible = true, onDesign }: { visible?: boolean; onDesign?: () => void }) {
  const liveDoc = useEditor((s) => s.doc);
  // While a sheet hides the strip, keep the last document so thumbnails aren't repainted for nothing.
  const [shown, setShown] = useState(liveDoc);
  if (visible && shown !== liveDoc) setShown(liveDoc);
  const doc = shown;

  const selected = useEditorSession((s) => s.selectedSlideId);
  const focusSlide = useEditorSession((s) => s.focusSlide);
  const addSlide = useEditor((s) => s.addSlide);
  const duplicateSlide = useEditor((s) => s.duplicateSlide);
  const deleteSlide = useEditor((s) => s.deleteSlide);
  const moveSlide = useEditor((s) => s.moveSlide);

  const assets = useAssets((s) => s.assets);
  // Compiling every slide is only worth it once the project has something that moves.
  const animated = useMemo(() => new Set(assets.some(isAnimatedMedia) ? doc.slideOrder.filter((id) => slideHasAnimatedMedia(doc, id, assets)) : []), [assets, doc]);
  const slides = materializeSlides(doc);
  const scenes = useMemo(() => new Map(doc.slideOrder.map((id) => [id, slideScene(doc, id)])), [doc]);
  const format = doc.format;
  const count = slides.length;
  const index = Math.max(0, doc.slideOrder.indexOf(selected));
  const selectedId = doc.slideOrder[index];

  const wrapRef = useRef<HTMLDivElement>(null);
  const scrollerRef = useRef<HTMLDivElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  /** Where the menu starts and where its caret points, along the strip's own direction. */
  const [menuAt, setMenuAt] = useState(0);
  const [caretAt, setCaretAt] = useState(0);

  const vertical = useLandscapePhone();
  const ratio = format.width / format.height;
  // The row fixes the height; the column fits a 52 × 72 box so a story doesn't fill the screen's height by itself.
  const thumbW = Math.round(vertical ? Math.min(52, 72 * ratio) : 56 * ratio);
  const thumbH = vertical ? Math.round(thumbW / ratio) : 56;

  const activeTile = () => scrollerRef.current?.querySelector<HTMLElement>(`[data-slide-id="${selectedId}"]`) ?? null;

  // Keep the selected thumbnail centred.
  useEffect(() => {
    if (!visible) return;
    const scroller = scrollerRef.current;
    const tile = activeTile();
    if (!scroller || !tile) return;
    const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    scroller.scrollTo({
      ...(vertical
        ? { top: tile.offsetTop - (scroller.clientHeight - tile.offsetHeight) / 2 }
        : { left: tile.offsetLeft - (scroller.clientWidth - tile.offsetWidth) / 2 }),
      behavior: reduce ? 'auto' : 'smooth',
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedId, index, visible, thumbW, vertical]);

  // Anchor the action bar to the selected thumbnail (above the row, beside the column), kept inside the strip's length.
  useLayoutEffect(() => {
    if (!menuOpen) return;
    const wrap = wrapRef.current;
    const tile = activeTile();
    const menu = popoverRef.current;
    if (!wrap || !tile || !menu) return;
    const place = () => {
      const wrapBox = wrap.getBoundingClientRect();
      const tileBox = tile.getBoundingClientRect();
      const length = vertical ? menu.offsetHeight : menu.offsetWidth;
      const room = vertical ? wrapBox.height : wrapBox.width;
      const inset = vertical ? 0 : 1;
      const centre = vertical ? tileBox.top - wrapBox.top + tileBox.height / 2 : tileBox.left - wrapBox.left + tileBox.width / 2;
      const start = Math.max(inset, Math.min(centre - length / 2, room - length - inset));
      setMenuAt(start);
      setCaretAt(Math.max(18, Math.min(centre - start, length - 18)));
    };
    place();
    const scroller = scrollerRef.current;
    scroller?.addEventListener('scroll', place, { passive: true });
    return () => scroller?.removeEventListener('scroll', place);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [menuOpen, selectedId, index, count, thumbW, vertical]);

  useEffect(() => { setMenuOpen(false); }, [selectedId, visible]);

  useEffect(() => {
    if (!menuOpen) return;
    const onDown = (event: PointerEvent) => {
      const target = event.target as Node;
      if (popoverRef.current?.contains(target) || activeTile()?.contains(target)) return;
      setMenuOpen(false);
    };
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') setMenuOpen(false); };
    window.addEventListener('pointerdown', onDown, true);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('pointerdown', onDown, true);
      window.removeEventListener('keydown', onKey);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [menuOpen, selectedId]);

  useBackLayer(menuOpen, () => setMenuOpen(false));

  const { drag, onPointerDown, wasDropped } = useSlideDrag(scrollerRef, vertical, (slideId, to) => {
    moveSlide(useEditor.getState().doc.slideOrder.indexOf(slideId), to);
    focusSlide(slideId);
  });
  const dragging = drag !== null;
  const liftedScene = drag ? scenes.get(drag.slideId) : undefined;
  useEffect(() => { if (dragging) setMenuOpen(false); }, [dragging]);

  const onSelect = (slideId: string) => {
    if (wasDropped()) return;
    if (slideId === selectedId) { mobileHaptic('selection'); setMenuOpen((open) => !open); }
    else focusSlide(slideId);
  };

  const onAdd = () => {
    addSlide(selectedId);
    focusSlide(useEditorSession.getState().selectedSlideId);
  };

  return (
    <div ref={wrapRef} className="mobile-strip relative shrink-0" hidden={!visible}>
      {menuOpen && (
        <div
          ref={popoverRef}
          role="menu"
          aria-label="Slide actions"
          className={`mobile-strip-menu absolute z-30 flex rounded-panel border border-line-strong bg-bg-overlay p-1 shadow-mobile-menu ${vertical ? 'right-[calc(100%+10px)]' : 'bottom-[calc(100%+10px)]'}`}
          style={vertical ? { top: menuAt } : { left: menuAt, maxWidth: 'calc(100% - 2px)' }}
        >
          {onDesign && <ActionButton label="Slide design" Icon={SlidersHorizontal} onClick={() => { setMenuOpen(false); onDesign(); }} />}
          <ActionButton label="Duplicate" Icon={Copy} onClick={() => { setMenuOpen(false); duplicateSlide(selectedId); }} />
          <ActionButton label="Move left" Icon={ChevronLeft} disabled={index === 0} onClick={() => moveSlide(index, index - 1)} />
          <ActionButton label="Move right" Icon={ChevronRight} disabled={index >= count - 1} onClick={() => moveSlide(index, index + 1)} />
          <ActionButton label="Delete" Icon={Trash2} danger disabled={count <= 1} onClick={() => { setMenuOpen(false); deleteSlide(selectedId); }} />
          <span
            aria-hidden
            className={`absolute h-2.5 w-2.5 rotate-45 border-line-strong bg-bg-overlay ${vertical ? '-right-[5px] -translate-y-1/2 border-r border-t' : '-bottom-[5px] -translate-x-1/2 border-b border-r'}`}
            style={vertical ? { top: caretAt } : { left: caretAt }}
          />
        </div>
      )}
      {drag && liftedScene && (
        // Beside the strip, not under the finger, so it's clear which slide is moving and where the marker is.
        <div aria-hidden className="mobile-slide-lifted">
          <SlidePreviewImage scene={liftedScene} format={format} width={thumbW} height={thumbH} />
        </div>
      )}
      <div
        ref={scrollerRef}
        className="mobile-strip-scroller no-scrollbar relative flex items-center gap-2.5 overflow-x-auto px-3"
        onPointerDown={onPointerDown}
        onContextMenu={(event) => event.preventDefault()}
      >
        {drag?.marker != null && <span aria-hidden className="mobile-slide-drop" data-testid="slide-drop-marker" style={vertical ? { top: drag.marker } : { left: drag.marker }} />}
        {slides.map((slide, i) => (
          <SlideTile
            key={slide.id}
            slide={slide}
            scene={scenes.get(slide.id)!}
            index={i}
            active={slide.id === selectedId}
            lifted={drag?.slideId === slide.id}
            animated={animated.has(slide.id)}
            thumbW={thumbW}
            thumbH={thumbH}
            format={format}
            onSelect={onSelect}
          />
        ))}
        <button
          type="button"
          aria-label="Add slide"
          onClick={onAdd}
          className="flex shrink-0 items-center justify-center rounded-lg border border-dashed border-line-strong text-ink-dim transition-colors active:border-accent active:bg-accent-soft active:text-accent"
          style={{ width: Math.max(thumbW, MIN_TILE), height: Math.max(thumbH, MIN_TILE) }}
        >
          <Plus size={22} aria-hidden />
        </button>
      </div>
    </div>
  );
}
