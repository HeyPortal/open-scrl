import { useEffect, useId, useRef, useState, type KeyboardEvent } from 'react';
import { createPortal } from 'react-dom';
import { UnfoldHorizontal } from 'lucide-react';
import { useEditor } from '@/store/editor';
import { useEditorSession } from '@/editor/sessionStore';
import { useEditorView } from '@/editor/viewStore';
import { Inspector } from '@/components/Inspector';
import { TOUCH_TABS, type TouchSubject, type TouchTab } from '@/components/inspector/touch';
import { mobileHaptic } from '@/lib/mobileHaptics';
import { useSheetHeader } from './BottomSheet';
import './selection/inspector.css';

/**
 * Properties for the current selection or the active slide when nothing is selected, shown inside the mobile inspector sheet.
 *
 * It is the desktop `Inspector` (so every control and edit behaves identically) wrapped in a
 * `.mobile-inspector` container whose CSS enlarges inputs, sliders and buttons for touch. Its sections are
 * split over category tabs, which replace the title in the sheet's header.
 * `onReplacePhoto` lets the shell open its photo picker from the Crop tab's Replace link;
 * without it the link is hidden (the selection bar has its own Replace button).
 */
export function MobileInspector({ onReplacePhoto, onChooseGrid }: { onReplacePhoto?: () => void; onChooseGrid?: () => void } = {}) {
  const ids = useEditorSession((s) => s.selectedLayerIds);
  const onlyKind = useEditor((s) => (ids.length === 1 ? s.doc.layers[ids[0]]?.kind : undefined));
  const subject: TouchSubject | null = ids.length > 1 ? 'multiple' : onlyKind ?? null;
  // Remembered by category, so picking another layer keeps Effects or Layout open when it has one too.
  const [picked, setPicked] = useState<TouchTab | null>(null);
  const tabs = subject ? TOUCH_TABS[subject] : [];
  const tab = tabs.some((item) => item.id === picked) ? picked! : tabs[0]?.id;
  const panelId = useId();
  const root = useRef<HTMLDivElement>(null);
  const header = useSheetHeader();

  // A new category starts at its top, not wherever the last one was scrolled to.
  useEffect(() => { root.current?.closest('.mobile-sheet-body')?.scrollTo?.({ top: 0 }); }, [tab]);

  const choose = (next: TouchTab) => {
    if (next !== tab) mobileHaptic('selection');
    setPicked(next);
  };
  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
    if (!step) return;
    event.preventDefault();
    event.stopPropagation();
    const index = (tabs.findIndex((item) => item.id === tab) + step + tabs.length) % tabs.length;
    choose(tabs[index].id);
    event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[index]?.focus();
  };

  if (!subject) {
    return <div ref={root} className="mobile-inspector"><WideViewRow /><Inspector onShowLayers={() => undefined} touch={{ onReplacePhoto, onChooseGrid }} /></div>;
  }
  const tablist = (
    <div role="tablist" aria-label="Properties" className="mobile-inspector-tabs" onKeyDown={onKeyDown} {...header?.drag}>
      {tabs.map(({ id, label }) => (
        <button key={id} id={`${panelId}-${id}`} type="button" role="tab" aria-selected={id === tab} aria-controls={panelId} tabIndex={id === tab ? 0 : -1} onClick={() => choose(id)}>
          <span>{label}</span>
        </button>
      ))}
    </div>
  );
  return (
    <div ref={root} className="mobile-inspector">
      {header?.host ? createPortal(tablist, header.host) : tablist}
      <div id={panelId} role="tabpanel" aria-labelledby={`${panelId}-${tab}`}>
        <Inspector onShowLayers={() => undefined} touch={{ onReplacePhoto, tab }} />
      </div>
    </div>
  );
}

function WideViewRow() {
  const wide = useEditorView((s) => s.wideMode);
  return (
    <div className="px-4 pb-1">
      <button type="button" className="btn btn-secondary w-full" aria-pressed={wide} onClick={() => useEditorView.getState().setWideMode(!wide)}>
        <UnfoldHorizontal size={16} aria-hidden /> Wide view
      </button>
    </div>
  );
}
