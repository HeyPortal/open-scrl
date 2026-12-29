import { describe, expect, it } from 'vitest';
import { feedAspectRatio, isStoryFormat } from '@/components/preview/shared';
import { DEFAULT_FORMAT, FORMATS } from './format';

describe('canvas formats', () => {
  it('has unique names and starts with IG Portrait', () => {
    expect(new Set(FORMATS.map((format) => format.name)).size).toBe(FORMATS.length);
    expect(DEFAULT_FORMAT).toEqual({ name: 'IG Portrait', width: 1080, height: 1350 });
  });

  it('keeps Instagram feed sizes within the shapes Instagram shows uncropped', () => {
    const feed = FORMATS.filter((format) => format.name.startsWith('IG ') && !isStoryFormat(format));
    expect(feed.map((format) => format.name)).toContain('IG Landscape 4:3');
    for (const format of feed) {
      expect(format.width).toBe(1080);
      // Video needs even dimensions.
      expect(format.height % 2).toBe(0);
      expect(feedAspectRatio(format)).toBeCloseTo(format.width / format.height, 1);
    }
  });

  it('matches the ratio in a name', () => {
    for (const { name, width, height } of FORMATS) {
      const ratio = /(\d+):(\d+)$/.exec(name);
      if (ratio) expect(width / height).toBeCloseTo(Number(ratio[1]) / Number(ratio[2]), 2);
    }
  });
});
