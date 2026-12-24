// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { sliderFill } from './ui';

describe('sliderFill', () => {
  it('fills from the left end when the range starts at zero or above', () => {
    expect(sliderFill(25, 0, 100)).toEqual({ '--from': '0%', '--fill': '25%' });
    expect(sliderFill(2.5, 1, 4)).toEqual({ '--from': '0%', '--fill': '50%' });
  });

  it('fills outward from zero when the range crosses it', () => {
    expect(sliderFill(0, -0.5, 0.5)).toEqual({ '--from': '50%', '--fill': '50%' });
    expect(sliderFill(0.25, -0.5, 0.5)).toEqual({ '--from': '50%', '--fill': '75%' });
    expect(sliderFill(-0.5, -0.5, 0.5)).toEqual({ '--from': '0%', '--fill': '50%' });
  });
});
