// @vitest-environment node
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { canvasTheme } from './canvasTheme';

const css = readFileSync('src/styles/studio/tokens.css', 'utf8');
const token = (name: string) => {
  const channels = css.match(new RegExp(`--c-${name}: (\\d+) (\\d+) (\\d+);`));
  if (!channels) throw new Error(`No --c-${name} token`);
  return channels.slice(1, 4).map(Number);
};
const hex = (color: string) => [1, 3, 5].map((i) => parseInt(color.slice(i, i + 2), 16));
const luminance = (rgb: number[]) => {
  const [r, g, b] = rgb.map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const contrast = (a: number[], b: number[]) => {
  const [low, high] = [luminance(a), luminance(b)].sort((x, y) => x - y);
  return (high + 0.05) / (low + 0.05);
};

describe('Studio palette', () => {
  it('draws the canvas in the interface colors', () => {
    expect(hex(canvasTheme.selection)).toEqual(token('accent-strong'));
    expect(hex(canvasTheme.placeholder.selectedIcon)).toEqual(token('accent'));
    expect(hex(canvasTheme.guide)).toEqual(token('brand-coral'));
    expect(hex(canvasTheme.gap)).toEqual(token('brand-sun'));
    expect(hex(canvasTheme.workspace)).toEqual(token('canvas-bg'));
  });

  it('keeps text on primary buttons at 4.5:1, also while hovered', () => {
    expect(contrast(token('accent-ink'), token('accent'))).toBeGreaterThanOrEqual(4.5);
    expect(contrast(token('accent-ink'), token('accent-hover'))).toBeGreaterThanOrEqual(4.5);
    expect(contrast(hex(canvasTheme.gapInk), hex(canvasTheme.gap))).toBeGreaterThanOrEqual(4.5);
  });

  it('keeps outlines, switches and slider tracks at 3:1', () => {
    expect(contrast(token('accent-strong'), [255, 255, 255])).toBeGreaterThanOrEqual(3);
    expect(contrast(token('accent-strong'), token('canvas-bg'))).toBeGreaterThanOrEqual(3);
    expect(contrast(token('accent'), token('bg-panel'))).toBeGreaterThanOrEqual(3);
    expect(contrast(token('track'), token('bg-panel'))).toBeGreaterThanOrEqual(3);
  });
});
