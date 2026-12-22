import { useEffect, useRef } from 'react';

/**
 * Makes the phone's Back button and back swipe close whatever is on top: a menu, a sheet, the Export page, then the
 * project itself. Every open layer owns one history entry with the same URL, so Back lands on ours instead of leaving.
 *
 * `position` counts how many of our entries are behind the page, and is stored in each entry so it survives a reload.
 * Entries are only added from a tap, never while handling Back: browsers skip entries a page adds without one.
 */
interface BackLayer { onBack: () => void }

const KEY = 'scrlBack';
const layers: BackLayer[] = [];
const readPosition = () => {
  const value = (history.state as Record<string, unknown> | null)?.[KEY];
  return typeof value === 'number' ? value : 0;
};
let position = 0;
let started = false;
let scheduled = false;
/** Set while our own `history.go()` is on its way; the browser reports it with the same event as the Back button. */
let travelling: number | undefined;

function settle() {
  scheduled = false;
  if (travelling !== undefined) return;
  const target = layers.length;
  while (position < target) {
    position += 1;
    history.pushState({ ...(history.state as object | null), [KEY]: position }, '');
  }
  if (position > target) travel(target - position);
}

/** Layers often swap within one tap (a menu closes as a sheet opens), so wait until they have all reported in. */
function schedule() {
  if (scheduled) return;
  scheduled = true;
  queueMicrotask(settle);
}

function travel(delta: number) {
  // Going past the start of the history reports nothing at all; don't wait for it forever.
  travelling = window.setTimeout(arrive, 1000);
  history.go(delta);
}

function arrive() {
  window.clearTimeout(travelling);
  travelling = undefined;
  position = readPosition();
  schedule();
}

function onPopState() {
  if (travelling !== undefined) { arrive(); return; }
  const next = readPosition();
  if (next > position) {
    // Forward, into an entry whose layer is long gone.
    const delta = position - next;
    position = next;
    travel(delta);
    return;
  }
  position = next;
  // A layer that has to stay (a project that couldn't be saved) gets its entry back with the next tap.
  for (const layer of layers.slice(next).reverse()) layer.onBack();
}

function start() {
  if (started) return;
  started = true;
  position = readPosition();
  window.addEventListener('popstate', onPopState);
  window.addEventListener('click', schedule, true);
}

/** Registers an open layer until the returned function is called. */
export function addBackLayer(onBack: () => void) {
  start();
  const layer = { onBack };
  layers.push(layer);
  schedule();
  return () => {
    const index = layers.indexOf(layer);
    if (index < 0) return;
    layers.splice(index, 1);
    schedule();
  };
}

/** After a reload the project is closed but its entries are still there, and each would swallow one press of Back. */
export function dropStaleBackEntries() {
  start();
  schedule();
}

/** While `active`, Back calls `onBack` (which should close the layer) instead of leaving the page. */
export function useBackLayer(active: boolean, onBack: () => void) {
  const latest = useRef(onBack);
  useEffect(() => { latest.current = onBack; });
  useEffect(() => (active ? addBackLayer(() => latest.current()) : undefined), [active]);
}
