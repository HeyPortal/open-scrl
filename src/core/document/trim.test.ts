// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { clipRange, formatClipTime, mediaKey, moveClip, parseClipTime, trimFor } from './trim';

describe('clip range', () => {
  it('plays the whole video without a usable trim', () => {
    const whole = { start: 0, end: 30, length: 30 };
    expect(clipRange(undefined, 30)).toEqual(whole);
    expect(clipRange(null, 30)).toEqual(whole);
    expect(clipRange({ start: 12, end: 12 }, 30)).toEqual(whole);
    expect(clipRange({ start: Number.NaN, end: 4 }, 30)).toEqual(whole);
    // The trim belongs to a longer video than this one.
    expect(clipRange({ start: 40, end: 50 }, 30)).toEqual(whole);
  });

  it('cuts a trim to the video, and trusts it when the length is unknown', () => {
    expect(clipRange({ start: 5, end: 15 }, 30)).toEqual({ start: 5, end: 15, length: 10 });
    expect(clipRange({ start: -2, end: 40 }, 30)).toEqual({ start: 0, end: 30, length: 30 });
    expect(clipRange({ start: 5, end: 15 })).toEqual({ start: 5, end: 15, length: 10 });
    expect(clipRange({ start: 5, end: 15 }, Infinity)).toEqual({ start: 5, end: 15, length: 10 });
  });

  it('stores nothing for the full video', () => {
    expect(trimFor({ start: 0, end: 30 }, 30)).toBeNull();
    expect(trimFor({ start: 0, end: 29.5 }, 30)).toEqual({ start: 0, end: 29.5 });
    expect(trimFor({ start: 1.00049, end: 30 }, 30)).toEqual({ start: 1, end: 30 });
  });
});

describe('moving a clip', () => {
  const range = { start: 5, end: 15 };
  it('keeps the ends in order and inside the video', () => {
    expect(moveClip(range, 'start', 8, 30)).toMatchObject({ start: 8, end: 15 });
    expect(moveClip(range, 'start', 20, 30).length).toBeCloseTo(0.1);
    expect(moveClip(range, 'end', 2, 30).end).toBeCloseTo(5.1);
    expect(moveClip(range, 'end', 99, 30).end).toBe(30);
  });
  it('slides without changing length', () => {
    expect(moveClip(range, 'both', 25, 30)).toMatchObject({ start: 20, end: 30 });
    expect(moveClip(range, 'both', -4, 30)).toMatchObject({ start: 0, end: 10 });
  });
});

it('formats and reads times', () => {
  expect([0, 5, 59.96, 75.5].map(formatClipTime)).toEqual(['0:00.0', '0:05.0', '1:00.0', '1:15.5']);
  expect(['75', '1:15', '1:15.5', '0:01:15', ' 2,5 '].map(parseClipTime)).toEqual([75, 75, 75.5, 75, 2.5]);
  expect(['', 'abc', '1:', '-3', '1:2:3:4'].map(parseClipTime)).toEqual([null, null, null, null, null]);
});

it('gives differently trimmed placements their own media', () => {
  expect(mediaKey({ assetId: 'a' })).toBe('a');
  expect(mediaKey({ assetId: 'a', trim: { start: 1, end: 2 } })).not.toBe(mediaKey({ assetId: 'a', trim: { start: 1, end: 3 } }));
});
