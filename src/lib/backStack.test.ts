import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { addBackLayer, dropStaleBackEntries } from './backStack';

const position = () => (history.state as { scrlBack?: number } | null)?.scrlBack ?? 0;
const settled = () => new Promise((resolve) => { setTimeout(resolve, 30); });
const back = async () => { history.back(); await settled(); };

describe('backStack', () => {
  const open: Array<() => void> = [];
  const layer = (name: string, log: string[]) => {
    const close = addBackLayer(() => { log.push(name); close(); });
    open.push(close);
    return close;
  };
  beforeEach(settled);
  afterEach(async () => { open.splice(0).forEach((close) => close()); await settled(); });

  it('closes one layer per press, the last opened first', async () => {
    const log: string[] = [];
    layer('project', log);
    await settled();
    layer('sheet', log);
    await settled();
    expect(position()).toBe(2);
    await back();
    expect(log).toEqual(['sheet']);
    await back();
    expect(log).toEqual(['sheet', 'project']);
    expect(position()).toBe(0);
  });

  it('gives the entry back when a layer is closed some other way', async () => {
    const log: string[] = [];
    layer('project', log);
    const close = layer('sheet', log);
    await settled();
    close();
    await settled();
    expect(position()).toBe(1);
    expect(log).toEqual([]);
    await back();
    expect(log).toEqual(['project']);
  });

  it('adds nothing when one layer makes way for another in the same tap', async () => {
    const push = vi.spyOn(history, 'pushState');
    const close = layer('menu', []);
    await settled();
    close();
    layer('sheet', []);
    await settled();
    expect(push).toHaveBeenCalledOnce();
    expect(position()).toBe(1);
    push.mockRestore();
  });

  it('steps back out of an entry whose layer is gone when Forward leads into it', async () => {
    const log: string[] = [];
    layer('sheet', log);
    await settled();
    await back();
    history.forward();
    await settled();
    expect(position()).toBe(0);
    expect(log).toEqual(['sheet']);
  });

  it('never adds an entry while handling Back, and gives a layer that stayed one with the next tap', async () => {
    const stay = vi.fn();
    open.push(addBackLayer(stay));
    await settled();
    const push = vi.spyOn(history, 'pushState');
    await back();
    expect(stay).toHaveBeenCalledOnce();
    expect(push).not.toHaveBeenCalled();
    document.body.click();
    await settled();
    expect(push).toHaveBeenCalledOnce();
    push.mockRestore();
    await back();
    expect(stay).toHaveBeenCalledTimes(2);
  });

  it('drops entries left over from before a reload', async () => {
    history.pushState({ scrlBack: 1 }, '');
    vi.resetModules();
    const fresh = await import('./backStack');
    fresh.dropStaleBackEntries();
    await settled();
    expect(position()).toBe(0);
    dropStaleBackEntries();
  });
});
