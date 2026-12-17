import { useCallback, useState } from 'react';
import { runProjectOperation, useProjectOperation } from './projectOperation';
import type { Format } from '@/types';
import type { GridTemplate } from '@/lib/grids';
import { useEditor } from '@/store/editor';
import type { ProjectSummary } from '@/store/editor';

/** Spacing (in canvas px) applied to the first slide when a project starts from a grid. */
export const STARTER_GAP = 16;
export const STARTER_MARGIN = 16;

export const BLANK = 'blank';

/**
 * Create and open flows shared by the desktop and phone home screens. `creating` is 'blank' or a
 * grid template id while a project is being created; only one create/open runs at a time.
 */
export function useHomeActions() {
  const openProject = useEditor((s) => s.openProject);
  const newProject = useEditor((s) => s.newProject);
  const [creating, setCreating] = useState<string | null>(null);
  const [openingId, setOpeningId] = useState<string | null>(null);
  const { busy, error: openError } = useProjectOperation();

  const create = useCallback((format: Format, name: string, template?: GridTemplate) => runProjectOperation(async () => {
    setCreating(template?.id ?? BLANK);
    try {
      await newProject(format, name);
      if (template && useEditor.getState().activeProjectId) {
        useEditor.getState().applyGrid(template, STARTER_GAP, STARTER_MARGIN);
      }
    } finally {
      setCreating(null);
    }
  }), [newProject]);

  const open = useCallback((project: Pick<ProjectSummary, 'id'>) => runProjectOperation(async () => {
    setOpeningId(project.id);
    try {
      await openProject(project.id);
      const { activeProjectId, readOnlyError } = useEditor.getState();
      if (!activeProjectId) throw new Error(readOnlyError || 'This project could not be opened.');
    } finally {
      setOpeningId(null);
    }
  }), [openProject]);

  const rename = (project: ProjectSummary, name: string) => runProjectOperation(() => useEditor.getState().renameProjectById(project.id, name));
  const duplicate = (project: ProjectSummary) => runProjectOperation(() => useEditor.getState().duplicateProjectById(project.id));
  const remove = (project: ProjectSummary) => runProjectOperation(() => useEditor.getState().deleteProjectById(project.id));
  const backupProject = (project: ProjectSummary) => runProjectOperation(async () => {
    const archive = await import('@/lib/projectArchive');
    await archive.backupProject(project);
  });

  return { creating, openingId, openError, busy, create, open, rename, duplicate, remove, backupProject };
}
