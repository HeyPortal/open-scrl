import { create } from 'zustand';
import { editorActivity } from '@/editor/activity';

/** The picker can finish after its Home screen unmounts. Acquire synchronously across both shells. */
export const useProjectOperation = create<{ busy: boolean; error: string | null }>(() => ({ busy: false, error: null }));

export async function runProjectOperation(work: () => Promise<unknown>, onError?: (message: string) => void) {
  if (useProjectOperation.getState().busy) return;
  useProjectOperation.setState({ busy: true, error: null });
  const release = editorActivity.begin();
  try {
    await work();
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Could not complete the project operation.';
    if (onError) onError(message);
    else useProjectOperation.setState({ error: message });
  } finally {
    release();
    useProjectOperation.setState({ busy: false });
  }
}
