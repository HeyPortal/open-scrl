// @vitest-environment node
import { describe, expect, it } from 'vitest';
import type Konva from 'konva';
import { createMobileHitTest } from './mobileHitTest';

function fakeAnchor(name: string, centerX: number, centerY: number, size = 18, hitStroke = 26): Konva.Rect {
  const x = centerX - size / 2;
  const y = centerY - size / 2;
  const transform = {
    copy: () => ({
      invert: () => ({
        point: (p: { x: number; y: number }) => ({ x: p.x - x, y: p.y - y }),
      }),
    }),
    point: (p: { x: number; y: number }) => ({ x: p.x + x, y: p.y + y }),
  };
  return {
    name: () => name,
    isVisible: () => true,
    isListening: () => true,
    width: () => size,
    height: () => size,
    strokeWidth: () => 2,
    hitStrokeWidth: () => hitStroke,
    getAbsoluteTransform: () => transform,
  } as unknown as Konva.Rect;
}

describe('createMobileHitTest', () => {
  it('picks the nearest overlapping Transformer handle instead of letting rotater steal top-center', () => {
    const topCenter = fakeAnchor('top-center _anchor', 100, 100);
    const rotater = fakeAnchor('rotater _anchor', 100, 80);
    const transformer = {
      isVisible: () => true,
      isListening: () => true,
      nodes: () => [{}],
      // Konva draws rotater after top-center, so reverse traversal visits rotater first.
      find: () => [topCenter, rotater],
    };
    const stage = {
      width: () => 400,
      height: () => 400,
      find: (selector: string) => (selector === 'Transformer' ? [transformer] : []),
    } as unknown as Konva.Stage;

    const hitTest = createMobileHitTest(stage, () => undefined);
    expect(hitTest({ x: 100, y: 100 })).toBe(topCenter);
    expect(hitTest({ x: 100, y: 80 })).toBe(rotater);
  });
});
