import { act, cleanup, renderHook } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import { deferred } from '@/test/deferred';
import { useEditor } from '@/store/editor';
import { runProjectOperation } from './projectOperation';
import { useHomeActions } from './useHomeActions';

afterEach(() => { cleanup(); vi.restoreAllMocks(); });

it('serializes Home and transfer work even before React rerenders, and recovers from errors', async () => {
  const restore = deferred();
  const open = vi.spyOn(useEditor.getState(), 'openProject').mockResolvedValue(undefined);
  const { result } = renderHook(useHomeActions);
  let pending!: Promise<void>;
  await act(async () => {
    pending = runProjectOperation(() => restore.promise);
    await result.current.open({ id: 'blocked' });
  });
  expect(open).not.toHaveBeenCalled();
  expect(result.current.busy).toBe(true);
  await act(async () => { restore.reject(new Error('Invalid backup')); await pending; });
  expect(result.current.openError).toBe('Invalid backup');
  expect(result.current.busy).toBe(false);
  await act(() => runProjectOperation(async () => undefined));
  expect(result.current.openError).toBeNull();
});
