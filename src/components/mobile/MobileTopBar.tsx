import { useEffect, useRef } from 'react';
import { ChevronLeft, Loader2, Redo2, Share, Smartphone, Undo2 } from 'lucide-react';
import { useEditor } from '@/store/editor';
import { useEditorSession } from '@/editor/sessionStore';
import { useEditorView } from '@/editor/viewStore';
import { useExport } from '@/editor/exportStore';
import { mobileHaptic } from '@/lib/mobileHaptics';
import { goToProjects } from './editorActions';

/** The second line of the title: says in words whether the work is on the device yet. */
function SaveStatus() {
  const status = useEditorSession((s) => s.saveStatus);
  const saveError = useEditor((s) => s.saveError);
  const label = saveError ? 'Not saved' : status === 'saved' ? 'Saved' : 'Saving…';
  return (
    <span role="status" aria-live="polite" className={`mobile-title-status ${saveError ? 'text-danger' : 'text-ink-dim'}`}>
      {label}
    </span>
  );
}

const barButton = 'flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-ink-dim transition-colors active:bg-bg-hover active:text-ink disabled:pointer-events-none disabled:opacity-30';

/** Project name and save state, history, preview and export, pinned above the canvas. */
export function MobileTopBar({ onOpenProject, onOpenExport }: { onOpenProject: () => void; onOpenExport: () => void }) {
  const projectId = useEditor((s) => s.doc.id);
  const docName = useEditor((s) => s.doc.name);
  const past = useEditor((s) => s.past.length);
  const future = useEditor((s) => s.future.length);
  const undo = useEditor((s) => s.undo);
  const redo = useEditor((s) => s.redo);
  const exporting = useExport((s) => s.exporting && s.projectId === projectId);

  // The preview covers the whole screen; hand focus back to the button that opened it.
  const previewOpen = useEditorView((s) => s.previewOpen);
  const previewButton = useRef<HTMLButtonElement>(null);
  const openedPreview = useRef(false);
  useEffect(() => {
    if (previewOpen || !openedPreview.current) return;
    openedPreview.current = false;
    previewButton.current?.focus({ preventScroll: true });
  }, [previewOpen]);

  return (
    <header className="mobile-topbar relative z-20 flex shrink-0 items-center px-0.5">
      <button type="button" className={barButton} aria-label="Projects" onClick={goToProjects}>
        <ChevronLeft size={24} aria-hidden />
      </button>
      {/* The status sits beside the button, not inside it, so its live region isn't hidden by the button's label. */}
      <div className="relative h-11 min-w-0 flex-1">
        <button
          type="button"
          className="mobile-title h-full w-full rounded-control px-1.5 text-left active:bg-bg-hover"
          aria-label={`Project settings: ${docName || 'Untitled'}`}
          onClick={onOpenProject}
        >
          <span className="mobile-title-name">{docName || 'Untitled'}</span>
        </button>
        <SaveStatus />
      </div>
      <button type="button" className={barButton} aria-label="Undo" disabled={past === 0} onClick={undo}>
        <Undo2 size={20} aria-hidden />
      </button>
      {/* Redo and Preview overlap the button before them by 4 px; all keep their full 44 px hit box. */}
      <button type="button" className={`${barButton} -ml-1`} aria-label="Redo" disabled={future === 0} onClick={redo}>
        <Redo2 size={20} aria-hidden />
      </button>
      <button
        ref={previewButton}
        type="button"
        className={`${barButton} -ml-1`}
        aria-label="Preview on phone"
        onClick={() => {
          mobileHaptic('selection');
          openedPreview.current = true;
          useEditorView.getState().setPreviewOpen(true);
        }}
      >
        <Smartphone size={20} aria-hidden />
      </button>
      <button type="button" className="flex h-11 min-w-11 shrink-0 items-center justify-center" aria-label={exporting ? 'Exporting' : 'Export'} onClick={onOpenExport}>
        <span className="mobile-export-button">
          {exporting ? <Loader2 size={17} className="animate-spin" aria-hidden /> : <Share size={17} aria-hidden />}
          <span className="mobile-export-label">Export</span>
        </span>
      </button>
    </header>
  );
}
