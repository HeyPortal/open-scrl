import { useCallback, useEffect, useRef, useState, type PointerEvent as ReactPointerEvent, type RefObject } from 'react';
import { editorActivity } from '@/editor/activity';
import { mobileHaptic } from '@/lib/mobileHaptics';

/** How long a thumbnail is held before it lifts. Shorter presses stay taps, and moving first scrolls the strip. */
const HOLD_MS = 320;
const SLOP = 8;
/** Holding a lifted slide this close to an end of the strip scrolls it, faster the closer it gets. */
const EDGE = 48;
const MAX_STEP = 11;
/** Half the space between two thumbnails, where the drop marker goes. */
const HALF_GAP = 5;

interface Press {
  pointerId: number;
  slideId: string;
  tile: HTMLElement;
  /** Finger position along the strip, now and when it went down. */
  at: number;
  start: number;
  cross: number;
  timer: number;
  frame: number;
  lifted: { from: number; to: number; release: () => void } | null;
}

export interface SlideDrag {
  slideId: string;
  /** Where the drop marker goes along the strip, or null while the slide would stay where it is. */
  marker: number | null;
}

/**
 * Press and hold a slide thumbnail, then drag it to reorder. The strip itself doesn't shift: a copy of the thumbnail
 * follows the finger (from `--drag-at` on the strip) and a marker shows where the slide will land. Escape, a lost
 * pointer or leaving the page cancels.
 */
export function useSlideDrag(scrollerRef: RefObject<HTMLElement | null>, vertical: boolean, onDrop: (slideId: string, to: number) => void) {
  const [drag, setDrag] = useState<SlideDrag | null>(null);
  const press = useRef<Press | null>(null);
  const listeners = useRef<Array<() => void>>([]);
  const dropped = useRef(false);
  const latest = useRef({ vertical, onDrop });
  useEffect(() => { latest.current = { vertical, onDrop }; });

  const tiles = useCallback(() => [...(scrollerRef.current?.querySelectorAll<HTMLElement>('[data-slide-id]') ?? [])], [scrollerRef]);

  /** Follows the finger and works out the new place from the layout. */
  const place = useCallback(() => {
    const current = press.current;
    const scroller = scrollerRef.current;
    if (!current?.lifted || !scroller) return;
    const along = latest.current.vertical;
    const begin = (el: HTMLElement) => (along ? el.offsetTop : el.offsetLeft);
    const finish = (el: HTMLElement) => begin(el) + (along ? el.offsetHeight : el.offsetWidth);
    const box = scroller.getBoundingClientRect();
    const [from, room, scrolled] = along ? [box.top, box.height, scroller.scrollTop] : [box.left, box.width, scroller.scrollLeft];
    const at = Math.max(0, Math.min(current.at - from, room));
    scroller.parentElement?.style.setProperty('--drag-at', `${at}px`);
    const all = tiles();
    const own = all.indexOf(current.tile);
    /** The gap under the finger: 0 is before the first slide. */
    const gap = all.filter((el) => (begin(el) + finish(el)) / 2 < at + scrolled).length;
    const to = gap > own ? gap - 1 : gap;
    if (to !== current.lifted.to) mobileHaptic('selection');
    current.lifted.to = to;
    const marker = to === own ? null : gap === 0 ? begin(all[0]) - HALF_GAP : finish(all[gap - 1]) + HALF_GAP;
    setDrag((shown) => (shown?.slideId === current.slideId && shown.marker === marker ? shown : { slideId: current.slideId, marker }));
  }, [scrollerRef, tiles]);

  const end = useCallback((commit: boolean) => {
    const current = press.current;
    if (!current) return;
    press.current = null;
    window.clearTimeout(current.timer);
    cancelAnimationFrame(current.frame);
    for (const stop of listeners.current.splice(0)) stop();
    if (!current.lifted) return;
    dropped.current = true;
    setDrag(null);
    const { from, to, release } = current.lifted;
    if (commit && from !== to) latest.current.onDrop(current.slideId, to);
    release();
  }, []);

  const lift = useCallback(() => {
    const current = press.current;
    const scroller = scrollerRef.current;
    const from = current ? tiles().indexOf(current.tile) : -1;
    if (!current || !scroller || from < 0) return;
    current.lifted = { from, to: from, release: editorActivity.begin() };
    mobileHaptic('confirm');
    place();
    const scrollNearEdge = () => {
      const box = scroller.getBoundingClientRect();
      const along = latest.current.vertical;
      const before = current.at - (along ? box.top : box.left);
      const after = (along ? box.bottom : box.right) - current.at;
      const pull = before < EDGE ? before - EDGE : after < EDGE ? EDGE - after : 0;
      if (pull) {
        const step = Math.max(-1, Math.min(1, pull / EDGE)) * MAX_STEP;
        scroller.scrollBy({ [along ? 'top' : 'left']: step, behavior: 'instant' });
        place();
      }
      current.frame = requestAnimationFrame(scrollNearEdge);
    };
    current.frame = requestAnimationFrame(scrollNearEdge);
  }, [place, scrollerRef, tiles]);

  const onPointerDown = (event: ReactPointerEvent) => {
    dropped.current = false;
    // One finger only: a second one landing mid-drag is ignored.
    if (press.current || event.button !== 0) return;
    const tile = (event.target as Element).closest<HTMLElement>('[data-slide-id]');
    if (!tile || tiles().length < 2) return;
    const [start, cross] = vertical ? [event.clientY, event.clientX] : [event.clientX, event.clientY];
    press.current = { pointerId: event.pointerId, slideId: tile.dataset.slideId!, tile, at: start, start, cross, frame: 0, lifted: null, timer: window.setTimeout(lift, HOLD_MS) };

    const onMove = (move: PointerEvent) => {
      const current = press.current;
      if (!current || move.pointerId !== current.pointerId) return;
      const [at, side] = latest.current.vertical ? [move.clientY, move.clientX] : [move.clientX, move.clientY];
      if (!current.lifted) {
        if (Math.hypot(at - current.start, side - current.cross) > SLOP) end(false);
        return;
      }
      current.at = at;
      place();
    };
    const onUp = (up: PointerEvent) => { if (up.pointerId === press.current?.pointerId) end(up.type === 'pointerup'); };
    const onKey = (key: KeyboardEvent) => {
      if (key.key !== 'Escape' || !press.current?.lifted) return;
      key.preventDefault();
      key.stopPropagation();
      end(false);
    };
    const cancel = () => end(false);
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onUp);
    window.addEventListener('keydown', onKey, true);
    window.addEventListener('blur', cancel);
    listeners.current.push(
      () => window.removeEventListener('pointermove', onMove),
      () => window.removeEventListener('pointerup', onUp),
      () => window.removeEventListener('pointercancel', onUp),
      () => window.removeEventListener('keydown', onKey, true),
      () => window.removeEventListener('blur', cancel),
    );
  };

  useEffect(() => {
    const scroller = scrollerRef.current;
    // React's touch handlers are passive, and only a prevented touchmove stops the strip scrolling under a lifted slide.
    const hold = (event: TouchEvent) => { if (press.current?.lifted && event.cancelable) event.preventDefault(); };
    scroller?.addEventListener('touchmove', hold, { passive: false });
    return () => {
      scroller?.removeEventListener('touchmove', hold);
      end(false);
    };
  }, [end, scrollerRef]);

  /** True for the click that follows a drop, which must not also open the slide's menu. */
  const wasDropped = () => {
    const was = dropped.current;
    dropped.current = false;
    return was;
  };

  return { drag, onPointerDown, wasDropped };
}
