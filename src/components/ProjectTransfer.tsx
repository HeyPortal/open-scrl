import { runProjectOperation } from './home/projectOperation';
import { useProjectRestore } from './home/useProjectRestore';
import { Archive, FolderOpen, Loader2 } from 'lucide-react';
import { useEditor } from '@/store/editor';
import { useToasts } from '@/store/toasts';
import { downloadBlob } from '@/export/ExportController';

export function ProjectTransfer({ backup = false, onRestored }: { backup?: boolean; onRestored?: () => void }) {
  const { busy, pick, reportError } = useProjectRestore(onRestored);
  const toast = useToasts((s) => s.addToast);
  const save = () => runProjectOperation(async () => {
    const doc = useEditor.getState().doc;
    const { createProjectArchive } = await import('@/lib/projectArchive');
    const blob = await createProjectArchive(doc);
    downloadBlob(blob, `${doc.name.replace(/[^a-z0-9-_]+/gi, '_') || 'post'}.openscrl`);
    toast('Project backup downloaded with original photos and edits.', 'success');
  }, reportError);
  return <div className="project-transfer flex flex-wrap items-center gap-2">
    {backup && <button type="button" className="btn btn-secondary" disabled={busy} onClick={() => void save()} title="Download a project backup with original photos and all edits">{busy ? <Loader2 size={14} className="animate-spin" aria-hidden /> : <Archive size={14} aria-hidden />} Backup project</button>}
    <button type="button" className="btn btn-secondary" disabled={busy} onClick={pick}><FolderOpen size={14} aria-hidden /> Restore backup</button>
  </div>;
}
