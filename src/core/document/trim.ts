import type { ImageLayer, VideoTrim } from '@/types';

/** Shortest clip the trimmer allows, in seconds. */
export const MIN_CLIP_SECONDS = 0.1;

/** The part of a video that plays, in seconds of the original file. */
export interface ClipRange {
  start: number;
  end: number;
  length: number;
}

const clamp = (value: number, min: number, max: number) => Math.min(max, Math.max(min, value));
const usable = (seconds: number | undefined) => seconds !== undefined && Number.isFinite(seconds) && seconds > 0 ? seconds : 0;

/**
 * The range a layer plays. A missing or unusable trim plays the whole file, and a trim that
 * outruns the file is cut to fit. Pass no duration when the length isn't known.
 */
export function clipRange(trim: VideoTrim | null | undefined, duration?: number): ClipRange {
  const full = usable(duration);
  const whole = { start: 0, end: full, length: full };
  if (!trim || !Number.isFinite(trim.start) || !Number.isFinite(trim.end)) return whole;
  const start = Math.max(0, trim.start);
  const end = full ? Math.min(full, trim.end) : trim.end;
  // Allow for rounding in either the trim or the stored duration.
  if (end - start < MIN_CLIP_SECONDS / 2) return whole;
  return { start, end, length: end - start };
}

/** What to store for a range: nothing when it covers the whole video. */
export function trimFor(range: Pick<ClipRange, 'start' | 'end'>, duration: number): VideoTrim | null {
  const round = (seconds: number) => Math.round(seconds * 1000) / 1000;
  if (range.start < 0.001 && range.end > duration - 0.001) return null;
  return { start: round(range.start), end: round(range.end) };
}

/** Tells apart placements that need their own frames: the same video can be trimmed differently on each layer. */
export function mediaKey(layer: Pick<ImageLayer, 'assetId' | 'trim'>): string {
  return layer.trim ? `${layer.assetId}@${layer.trim.start}-${layer.trim.end}` : `${layer.assetId}`;
}

export type TrimEdge = 'start' | 'end' | 'both';

/** Moves one end of the range, or slides the whole range without changing its length. */
export function moveClip(range: Pick<ClipRange, 'start' | 'end'>, edge: TrimEdge, to: number, duration: number): ClipRange {
  const shortest = Math.min(MIN_CLIP_SECONDS, duration);
  let { start, end } = range;
  if (edge === 'start') start = clamp(to, 0, end - shortest);
  else if (edge === 'end') end = clamp(to, start + shortest, duration);
  else {
    const length = end - start;
    start = clamp(to, 0, duration - length);
    end = start + length;
  }
  start = Math.max(0, start);
  end = Math.min(duration, end);
  return { start, end, length: end - start };
}

/** `m:ss.s`, the precision the trimmer's arrow keys move by. */
export function formatClipTime(seconds: number): string {
  const tenths = Math.max(0, Math.round(seconds * 10));
  const minutes = Math.floor(tenths / 600);
  return `${minutes}:${((tenths % 600) / 10).toFixed(1).padStart(4, '0')}`;
}

/** Reads `75`, `1:15`, `1:15.5` or `0:01:15`; null when it isn't a time. */
export function parseClipTime(text: string): number | null {
  const parts = text.trim().replace(',', '.').split(':');
  if (parts.length > 3 || !parts.every((part, i) => (i === parts.length - 1 ? /^(\d+\.?\d*|\.\d+)$/ : /^\d+$/).test(part))) return null;
  return parts.reduce((total, part) => total * 60 + Number(part), 0);
}
