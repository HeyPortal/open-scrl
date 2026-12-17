import { runProjectOperation, useProjectOperation } from './projectOperation';
import { useEditor } from '@/store/editor';
import { useAssets } from '@/store/assets';
import { useToasts } from '@/store/toasts';
import { listProjectSummaries } from '@/storage/database';

/** Picks a backup file and opens it as a new project. Errors go to a toast in the editor and to the home screen's alert otherwise. */
export function useProjectRestore(onRestored?: () => void) {
  const busy = useProjectOperation((s) => s.busy);
  const toast = useToasts((s) => s.addToast);
  const reportError = useEditor((s) => s.activeProjectId) ? (message: string) => toast(message, 'error') : undefined;
  const restore = (file: File, initiatingProjectId: string | null) => runProjectOperation(async () => {
    await useEditor.getState().saveToDisk();
    const { restoreProjectArchive } = await import('@/lib/projectArchive');
    const doc = await restoreProjectArchive(file);
    useEditor.setState({ projects: await listProjectSummaries() });
    if (useEditor.getState().activeProjectId !== initiatingProjectId) {
      toast('Backup restored to your projects list.', 'success');
      return;
    }
    await useEditor.getState().openProject(doc.id);
    if (useEditor.getState().activeProjectId !== doc.id) {
      throw new Error(useEditor.getState().readOnlyError || 'The restored project could not be opened.');
    }
    await useAssets.getState().loadForProject(doc.id);
    toast('Backup restored as a new project.', 'success');
    onRestored?.();
  }, reportError);
  // Create the picker on demand so pages never carry a second hidden file input beside media import.
  const pick = () => {
    const projectId = useEditor.getState().activeProjectId;
    const input = document.createElement('input');
    input.type = 'file'; input.accept = '.openscrl,.zip';
    input.onchange = () => { const file = input.files?.[0]; if (file && useEditor.getState().activeProjectId === projectId) void restore(file, projectId); };
    input.click();
  };
  return { busy, pick, reportError };
}
