import { createContext, useContext, useLayoutEffect, useRef, useState, type PointerEventHandler, type ReactNode } from 'react';
import { X } from 'lucide-react';

export type SheetDetent = 'half' | 'full';

/** Drag distance (px) past which releasing the handle changes detent or closes. */
const SNAP_DISTANCE = 56;
/** Movement (px) that turns a press on the header into a drag. */
const DRAG_START = 6;
const fixedHeight = () => window.matchMedia?.('(orientation: landscape) and (max-height: 500px)').matches;

interface SheetHeader {
  /** Where sheet content can portal its tabs, which then take the title's place. */
  host: HTMLElement | null;
  /** Spread on whatever goes in there, so a drag that starts on it still resizes the sheet. */
  drag: Record<'onPointerDown' | 'onPointerMove' | 'onPointerUp' | 'onPointerCancel', PointerEventHandler<HTMLElement>>;
}
const SheetHeaderContext = createContext<SheetHeader | null>(null);

/** The header of the sheet this content is in, or null outside a sheet. */
export const useSheetHeader = () => useContext(SheetHeaderContext);

interface BottomSheetProps {
  title: string;
  /** Which content is showing. A different one starts at its top instead of where the last was scrolled to. */
  view?: string;
  detent: SheetDetent;
  onDetentChange: (detent: SheetDetent) => void;
  onClose: () => void;
  /** Extra controls shown before the close button. */
  headerAction?: ReactNode;
  children: ReactNode;
}

/**
 * An in-flow bottom panel for the mobile editor. It sits between the canvas
 * and the dock, so the canvas shrinks to stay visible above it. Drag the
 * handle up to expand, down to collapse, or further down to close. Content with
 * tabs puts them in the header (`useSheetHeader`), which leaves more room for controls.
 */
export function BottomSheet({ title, view, detent, onDetentChange, onClose, headerAction, children }: BottomSheetProps) {
  const sheetRef = useRef<HTMLElement>(null);
  const drag = useRef<{ id: number; y: number; height: number; onTab: boolean; moving: boolean } | null>(null);
  const [tabHost, setTabHost] = useState<HTMLElement | null>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => { if (bodyRef.current) bodyRef.current.scrollTop = 0; }, [view]);
  const [dragHeight, setDragHeight] = useState<number | null>(null);

  const onPointerDown = (event: React.PointerEvent<HTMLElement>) => {
    if (fixedHeight()) return;
    const height = sheetRef.current?.getBoundingClientRect().height ?? 0;
    const onTab = !!(event.target as Element).closest('[role="tab"]');
    drag.current = { id: event.pointerId, y: event.clientY, height, onTab, moving: false };
    // Capturing here would take the click away from the tab, so a press on one waits until it moves.
    if (!onTab) event.currentTarget.setPointerCapture(event.pointerId);
  };
  const onPointerMove = (event: React.PointerEvent<HTMLElement>) => {
    const start = drag.current;
    if (!start || start.id !== event.pointerId) return;
    if (!start.moving) {
      if (start.onTab && event.pointerType === 'mouse' && !event.buttons) { drag.current = null; return; }
      if (Math.abs(event.clientY - start.y) < DRAG_START) return;
      start.moving = true;
      if (start.onTab) event.currentTarget.setPointerCapture(event.pointerId);
    }
    setDragHeight(Math.max(96, start.height - (event.clientY - start.y)));
  };
  const onPointerEnd = (event: React.PointerEvent<HTMLElement>) => {
    const start = drag.current;
    if (!start || start.id !== event.pointerId) return;
    drag.current = null;
    setDragHeight(null);
    const delta = event.clientY - start.y;
    if (event.type === 'pointercancel' || fixedHeight()) return;
    if (Math.abs(delta) < DRAG_START) {
      if (!start.onTab) onDetentChange(detent === 'half' ? 'full' : 'half');
    } else if (delta < -SNAP_DISTANCE) {
      onDetentChange('full');
    } else if (delta > SNAP_DISTANCE) {
      if (detent === 'full' && delta < SNAP_DISTANCE * 3) onDetentChange('half');
      else onClose();
    }
  };
  const handlers = { onPointerDown, onPointerMove, onPointerUp: onPointerEnd, onPointerCancel: onPointerEnd };

  return (
    <section
      ref={sheetRef}
      aria-label={title}
      data-detent={detent}
      className={`mobile-sheet relative flex shrink-0 flex-col overflow-hidden ${
        dragHeight === null ? 'transition-[height] duration-200 ease-out' : ''
      }`}
      style={{ height: dragHeight ?? (detent === 'full' ? 'var(--sheet-full)' : 'var(--sheet-half)') }}
    >
      <div
        className="flex shrink-0 touch-none cursor-grab flex-col items-center pt-2"
        {...handlers}
      >
        <button
          type="button"
          className="mobile-sheet-handle h-1.5 w-10 rounded-full bg-ink-faint/50"
          aria-label={detent === 'half' ? `Expand ${title}` : `Collapse ${title}`}
          onClick={(event) => {
            // Pointer handlers already toggle on tap; keep keyboard activation working.
            if (event.detail === 0 && !fixedHeight()) onDetentChange(detent === 'half' ? 'full' : 'half');
          }}
        />
        <div className="flex h-11 w-full items-center gap-2 px-4">
          <div ref={setTabHost} className="mobile-sheet-tabs" />
          <h2 className="heading-md min-w-0 flex-1 truncate text-ink">{title}</h2>
          {headerAction && <div className="flex items-center gap-2" onPointerDown={(event) => event.stopPropagation()}>{headerAction}</div>}
          <button
            type="button"
            className="flex h-9 w-9 items-center justify-center rounded-full bg-bg-inset text-ink-dim transition-colors active:bg-bg-hover active:text-ink"
            aria-label={`Close ${title}`}
            onPointerDown={(event) => event.stopPropagation()}
            onClick={onClose}
          >
            <X size={18} aria-hidden />
          </button>
        </div>
      </div>
      <div ref={bodyRef} className="mobile-sheet-body min-h-0 flex-1 overflow-y-auto overscroll-contain pb-4">
        <SheetHeaderContext.Provider value={{ host: tabHost, drag: handlers }}>{children}</SheetHeaderContext.Provider>
      </div>
    </section>
  );
}
