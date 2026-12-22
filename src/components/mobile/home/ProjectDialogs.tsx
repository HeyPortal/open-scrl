import { useEffect, useId, useLayoutEffect, useRef, useState, type PointerEvent, type ReactNode } from 'react';
import { Archive, Check, Loader2 } from 'lucide-react';
import type { ProjectSummary } from '@/store/editor';
import { useProjectOperation } from '../../home/projectOperation';
import { useBackLayer } from '@/lib/backStack';

/**
 * A bottom sheet on the native modal <dialog>, which supplies the inert page, focus containment, Escape and Android's
 * Back; the back layer adds the iPhone's back swipe. It rides above the on-screen keyboard, which would otherwise cover a sheet pinned to the bottom.
 */
function SheetDialog({ labelledBy, describedBy, onClose, children }: { labelledBy: string; describedBy?: string; onClose: () => void; children: ReactNode }) {
  const ref = useRef<HTMLDialogElement>(null);
  const pressedOutside = useRef(false);
  useBackLayer(true, onClose);

  useLayoutEffect(() => {
    const dialog = ref.current!;
    dialog.showModal();
    // React's autoFocus runs before the dialog is open, and showModal() would otherwise pick the first button.
    dialog.querySelector<HTMLElement>('[data-autofocus]')?.focus();
    // Closing before React removes the element lets the browser put focus back on the button that opened it.
    return () => dialog.close();
  }, []);

  useEffect(() => {
    const viewport = window.visualViewport;
    if (!viewport) return;
    const place = () => ref.current?.style.setProperty('--keyboard', `${Math.max(0, window.innerHeight - viewport.height - viewport.offsetTop)}px`);
    place();
    viewport.addEventListener('resize', place);
    viewport.addEventListener('scroll', place);
    return () => {
      viewport.removeEventListener('resize', place);
      viewport.removeEventListener('scroll', place);
    };
  }, []);

  // Same as closedby="any", which Safari lacks: both ends of the tap must land outside, so selecting text can't dismiss it.
  const outside = (event: PointerEvent) => {
    const box = ref.current!.getBoundingClientRect();
    return event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom;
  };

  return (
    <dialog
      ref={ref}
      className="home-dialog"
      aria-labelledby={labelledBy}
      aria-describedby={describedBy}
      // Strict Mode closes and reopens the dialog on mount; that late close event is not a dismissal.
      onClose={() => { if (!ref.current?.open) onClose(); }}
      onPointerDown={(event) => { pressedOutside.current = outside(event); }}
      onPointerUp={(event) => { if (pressedOutside.current && outside(event)) ref.current?.close(); }}
    >
      {children}
    </dialog>
  );
}

export function RenameProjectDialog({ project, onRename, onClose }: { project: ProjectSummary; onRename: (project: ProjectSummary, name: string) => void; onClose: () => void }) {
  const id = useId();
  const [name, setName] = useState(project.name);
  const next = name.trim();
  return (
    <SheetDialog labelledBy={`${id}-title`} onClose={onClose}>
      <form onSubmit={(event) => {
        event.preventDefault();
        if (!next) return;
        if (next !== project.name) onRename(project, next);
        onClose();
      }}>
        <h1 id={`${id}-title`} className="home-dialog-title">Rename project</h1>
        <input
          data-autofocus
          className="home-dialog-input"
          value={name}
          onChange={(event) => setName(event.target.value)}
          onFocus={(event) => event.currentTarget.select()}
          aria-label="Project name"
          autoComplete="off"
          autoCapitalize="sentences"
          enterKeyHint="done"
          maxLength={120}
        />
        <div className="home-dialog-actions">
          <button type="button" className="home-dialog-button" onClick={onClose}>Cancel</button>
          <button type="submit" className="home-dialog-button home-dialog-primary" disabled={!next}>Save</button>
        </div>
      </form>
    </SheetDialog>
  );
}

export function DeleteProjectDialog({ project, onBackup, onDelete, onClose }: { project: ProjectSummary; onBackup: (project: ProjectSummary) => Promise<void>; onDelete: (project: ProjectSummary) => void; onClose: () => void }) {
  const id = useId();
  const { busy, error } = useProjectOperation();
  const [backup, setBackup] = useState<'idle' | 'saving' | 'saved' | 'failed'>('idle');
  const backUp = async () => {
    setBackup('saving');
    await onBackup(project);
    setBackup(useProjectOperation.getState().error ? 'failed' : 'saved');
  };
  return (
    <SheetDialog labelledBy={`${id}-title`} describedBy={`${id}-text`} onClose={onClose}>
      <h1 id={`${id}-title`} className="home-dialog-title">Delete “{project.name}”?</h1>
      <p id={`${id}-text`} className="home-dialog-text">
        The project and any media only it uses will be removed from this device. This can’t be undone.
      </p>
      <button type="button" className="home-dialog-button home-dialog-backup" disabled={busy} onClick={() => void backUp()}>
        {backup === 'saving' ? <Loader2 size={17} className="animate-spin" aria-hidden /> : backup === 'saved' ? <Check size={17} aria-hidden /> : <Archive size={17} aria-hidden />}
        {backup === 'saving' ? 'Backing up…' : backup === 'saved' ? 'Back up again' : 'Back up first'}
      </button>
      <p role="status" className="home-dialog-status" data-tone={backup === 'failed' ? 'danger' : undefined}>
        {backup === 'saved' ? 'Backup download started. Keep the file to restore this project later.' : backup === 'failed' ? `The backup didn’t work. ${error ?? ''}` : ''}
      </p>
      <div className="home-dialog-actions">
        {/* The safe choice takes focus, so Enter can't delete by accident. */}
        <button type="button" data-autofocus className="home-dialog-button" onClick={onClose}>Cancel</button>
        <button type="button" className="home-dialog-button home-dialog-danger" disabled={busy} onClick={() => { onDelete(project); onClose(); }}>Delete</button>
      </div>
    </SheetDialog>
  );
}
