import { useCallback, useEffect, useRef, useState, type PointerEvent, type ReactNode, type WheelEvent } from 'react';
import { editorActivity } from '@/editor/activity';
import { useSlides } from '../shared';

type SlideEntry = ReturnType<typeof useSlides>[number];

export const COUNTER_HIDE_MS = 1500;

/** Shows a HUD element on mount and on each signal change, then fades it after `delayMs`. */
export function useAutoHide(signal: number, pinned: boolean, delayMs = COUNTER_HIDE_MS) {
  const [visible, setVisible] = useState(true);
  useEffect(() => {
    setVisible(true);
    if (pinned) return;
    const timer = window.setTimeout(() => setVisible(false), delayMs);
    return () => window.clearTimeout(timer);
  }, [delayMs, pinned, signal]);
  return visible;
}

interface MobileCarouselProps {
  width: number;
  height: number;
  index: number;
  onIndex: (i: number) => void;
  children: (slide: SlideEntry, width: number, height: number) => ReactNode;
  showCounter?: boolean;
  counterClassName?: string;
  counterVisible?: boolean;
  immersive?: boolean;
  onTap?: () => void;
  onDoubleTap?: () => void;
  onSwipeActivity?: (dragging: boolean) => void;
  overlay?: ReactNode;
}

/** Touch-first 1:1 swipe carousel with axis lock, rubber-band edges, velocity flick, and auto-hiding counter. */
export function MobileCarousel({
  width,
  height,
  index,
  onIndex,
  children,
  showCounter = true,
  counterClassName,
  counterVisible,
  immersive = false,
  onTap,
  onDoubleTap,
  onSwipeActivity,
  overlay,
}: MobileCarouselProps) {
  const slides = useSlides();
  const count = slides.length;
  const [dx, setDx] = useState(0);
  const [dragging, setDragging] = useState(false);
  const [activityTick, setActivityTick] = useState(0);

  const drag = useRef<{ x: number; y: number; t: number; id: number; locked: 'none' | 'x' | 'y' } | null>(null);
  const didDrag = useRef(false);
  const lastTap = useRef<{ t: number; x: number; y: number }>({ t: 0, x: 0, y: 0 });
  const wheel = useRef({ acc: 0, locked: false, timer: 0 });
  const releaseActivity = useRef<(() => void) | null>(null);

  const go = useCallback((i: number) => onIndex(Math.max(0, Math.min(count - 1, i))), [count, onIndex]);

  const releaseDragHold = useCallback(() => {
    releaseActivity.current?.();
    releaseActivity.current = null;
  }, []);

  const cancelDrag = useCallback(() => {
    if (!drag.current) return;
    drag.current = null;
    setDx(0);
    setDragging(false);
    releaseDragHold();
    onSwipeActivity?.(false);
  }, [onSwipeActivity, releaseDragHold]);

  useEffect(() => {
    const wheelState = wheel.current;
    window.addEventListener('blur', cancelDrag);
    return () => {
      window.removeEventListener('blur', cancelDrag);
      window.clearTimeout(wheelState.timer);
      releaseDragHold();
    };
  }, [cancelDrag, releaseDragHold]);

  const ownCounterVisible = useAutoHide(index * 1000 + activityTick, dragging);
  const showPill = counterVisible ?? ownCounterVisible;

  const onDown = (e: PointerEvent<HTMLDivElement>) => {
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    // Ignore secondary touches during an active swipe.
    if (drag.current) return;
    didDrag.current = false;
    drag.current = { x: e.clientX, y: e.clientY, t: performance.now(), id: e.pointerId, locked: 'none' };
  };

  const onMove = (e: PointerEvent<HTMLDivElement>) => {
    const state = drag.current;
    if (!state || e.pointerId !== state.id) return;
    const rawDx = e.clientX - state.x;
    const rawDy = e.clientY - state.y;

    if (state.locked === 'none') {
      if (Math.abs(rawDx) < 6 && Math.abs(rawDy) < 6) return;
      if (Math.abs(rawDx) >= Math.abs(rawDy)) {
        state.locked = 'x';
        didDrag.current = true;
        e.currentTarget.setPointerCapture?.(e.pointerId);
        releaseActivity.current ??= editorActivity.begin();
        setDragging(true);
        setActivityTick((n) => n + 1);
        onSwipeActivity?.(true);
      } else {
        state.locked = 'y';
        return;
      }
    }

    if (state.locked === 'x') {
      let next = rawDx;
      // Rubber-band past the first and last slide.
      if ((index === 0 && next > 0) || (index === count - 1 && next < 0)) next /= 3;
      setDx(next);
    }
  };

  const finish = (e: PointerEvent<HTMLDivElement>, cancelled: boolean) => {
    const start = drag.current;
    if (!start || e.pointerId !== start.id) return;
    drag.current = null;
    setDx(0);
    setDragging(false);
    releaseDragHold();
    if (start.locked === 'x') {
      onSwipeActivity?.(false);
      if (!cancelled) {
        const moved = e.clientX - start.x;
        const velocity = moved / Math.max(1, performance.now() - start.t);
        if (moved < -width * 0.2 || velocity < -0.45) go(index + 1);
        else if (moved > width * 0.2 || velocity > 0.45) go(index - 1);
      }
    }
  };

  const onWheel = (e: WheelEvent<HTMLDivElement>) => {
    if (Math.abs(e.deltaX) <= Math.abs(e.deltaY)) return;
    const w = wheel.current;
    window.clearTimeout(w.timer);
    w.timer = window.setTimeout(() => { w.acc = 0; w.locked = false; }, 180);
    if (w.locked) return;
    w.acc += e.deltaX;
    if (Math.abs(w.acc) > 40) {
      go(index + (w.acc > 0 ? 1 : -1));
      w.locked = true;
      setActivityTick((n) => n + 1);
      onSwipeActivity?.(false);
    }
  };

  const onClick = (e: React.MouseEvent<HTMLDivElement>) => {
    if (didDrag.current) {
      didDrag.current = false;
      return;
    }
    if (onDoubleTap) {
      const now = performance.now();
      const prev = lastTap.current;
      if (now - prev.t < 320 && Math.hypot(e.clientX - prev.x, e.clientY - prev.y) < 48) {
        lastTap.current = { t: 0, x: 0, y: 0 };
        onDoubleTap();
        return;
      }
      lastTap.current = { t: now, x: e.clientX, y: e.clientY };
    }
    onTap?.();
  };

  return (
    <div
      className={`mprev-carousel${immersive ? ' mprev-carousel-immersive' : ''}`}
      style={{ width, height }}
      onPointerDown={onDown}
      onPointerMove={onMove}
      onPointerUp={(e) => finish(e, false)}
      onPointerCancel={(e) => finish(e, true)}
      onWheel={onWheel}
      onClick={onClick}
    >
      <div
        className={`mprev-track${dragging ? '' : ' mprev-track-animated'}`}
        style={{ transform: `translate3d(${-index * width + dx}px, 0, 0)` }}
      >
        {slides.map((slide) => (
          <div key={slide.id} className="mprev-slide" style={{ width }}>
            {children(slide, width, height)}
          </div>
        ))}
      </div>
      {showCounter && count > 1 && (
        <span
          className={`mprev-counter${showPill ? '' : ' mprev-counter-hidden'}${counterClassName ? ` ${counterClassName}` : ''}`}
          aria-hidden="true"
        >
          {index + 1}/{count}
        </span>
      )}
      {overlay}
    </div>
  );
}

/** Instagram-style carousel indicator dots; shrinks outer dots when there are more than five slides. */
export function InstagramDots({
  count,
  index,
  className,
  onDark = false,
}: {
  count: number;
  index: number;
  className?: string;
  onDark?: boolean;
}) {
  if (count <= 1) return null;

  const dots: { i: number; size: 'lg' | 'md' | 'sm' }[] = [];
  if (count <= 5) {
    for (let i = 0; i < count; i++) dots.push({ i, size: 'lg' });
  } else {
    const center = Math.max(2, Math.min(count - 3, index));
    for (let i = 0; i < count; i++) {
      const offset = Math.abs(i - center);
      if (offset > 3) continue;
      let size: 'lg' | 'md' | 'sm' = 'lg';
      if (offset === 3) size = 'sm';
      else if (offset === 2 && ((i < center && i > 0) || (i > center && i < count - 1))) size = 'md';
      dots.push({ i, size });
    }
  }

  return (
    <span
      className={`mprev-dots${onDark ? ' mprev-dots-on-dark' : ''}${className ? ` ${className}` : ''}`}
      aria-label={`Slide ${index + 1} of ${count}`}
    >
      {dots.map(({ i, size }) => (
        <span
          key={i}
          className={`mprev-dot mprev-dot-${size}${i === index ? ' mprev-dot-active' : ''}`}
        />
      ))}
    </span>
  );
}
