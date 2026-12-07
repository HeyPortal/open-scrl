import { describe, expect, it } from 'vitest';
import { encodeGainJPEG, parseGainJPEG, parseISO } from './jpeg';
import { appleGain, appleHeadroom, attenuateGain, COMMON_STOPS, decodeGainChannel, normalizeGain, normalizeGainRGB, OUTPUT_OFFSET, outputMetadata, rgb, validateMetadata } from './metadata';
import { readAppleHeadroom } from './apple';
import { orientPixels } from './orientation';

const tinyJPEG = new Uint8Array([255, 216, 255, 218, 0, 2, 1, 255, 0, 2, 255, 208, 3, 255, 217]);
const blob = (bytes: Uint8Array) => ({ arrayBuffer: async () => bytes.slice().buffer }) as Blob;
const metadata = { ...outputMetadata, gainMapMax: rgb(2), hdrCapacityMax: 2 };

describe('gain-map JPEG container', () => {
  it('round trips secondary JPEG bytes and ISO metadata with stuffed and restart markers', async () => {
    const encoded = await encodeGainJPEG(blob(tinyJPEG), blob(tinyJPEG), 1, 1, metadata);
    const parsed = parseGainJPEG(encoded)!;
    expect([...parsed.gain.slice(-tinyJPEG.length + 2)]).toEqual([...tinyJPEG.slice(2)]);
    expect(parsed.metadata.gainMapMin).toEqual(metadata.gainMapMin);
    expect(parsed.metadata.gainMapMax).toEqual(metadata.gainMapMax);
    expect(parsed.metadata.gamma).toEqual(metadata.gamma);
    expect(parsed.metadata.hdrCapacityMin).toBe(metadata.hdrCapacityMin);
    expect(parsed.metadata.hdrCapacityMax).toBe(metadata.hdrCapacityMax);
    for (let c = 0; c < 3; c++) {
      expect(parsed.metadata.offsetSdr[c]).toBeCloseTo(OUTPUT_OFFSET, 8);
      expect(parsed.metadata.offsetHdr[c]).toBeCloseTo(OUTPUT_OFFSET, 8);
    }
    expect(parsed.orientation).toBe(1);
    const text = new TextDecoder().decode(encoded);
    expect(text).toContain('http://ns.adobe.com/hdr-gain-map/1.0/');
    expect(text).toContain('urn:iso:std:iso:ts:21496:-1');
    expect(text).toContain('MPF\0');
  });
  it('reads XMP-only gain maps as well as ISO gain maps', async () => {
    const encoded = await encodeGainJPEG(blob(tinyJPEG), blob(tinyJPEG), 1, 1, metadata);
    // Make the ISO namespace unrecognized without moving any MPF offsets.
    const ns = new TextEncoder().encode('urn:iso:std:iso:ts:21496:-1');
    for (let p = 0; p < encoded.length; p++) if (ns.every((b, i) => encoded[p + i] === b)) encoded[p] = 120;
    const parsed = parseGainJPEG(encoded)!;
    expect(parsed.metadata.gainMapMax).toEqual(rgb(2));
    expect(parsed.metadata.offsetSdr).toEqual(rgb(OUTPUT_OFFSET));
    expect(parsed.metadata.offsetHdr).toEqual(rgb(OUTPUT_OFFSET));
  });
  it('does not identify a regular JPEG or PNG as HDR', () => {
    expect(parseGainJPEG(tinyJPEG)).toBeNull();
    expect(parseGainJPEG(new Uint8Array([137, 80, 78, 71]))).toBeNull();
  });
  it('rejects truncated images and malicious MPF offsets', async () => {
    const encoded = await encodeGainJPEG(blob(tinyJPEG), blob(tinyJPEG), 1, 1, metadata);
    expect(() => parseGainJPEG(encoded.subarray(0, encoded.length - 1))).toThrow();
    const mpf = new TextDecoder().decode(encoded).indexOf('MPF\0');
    // Locate the second MPEntry from the TIFF IFD, then corrupt its image offset.
    const t = new DataView(encoded.buffer, mpf + 4);
    const le = encoded[mpf + 4] === 73, ifd = t.getUint32(4, le);
    for (let i = 0; i < t.getUint16(ifd, le); i++) {
      const p = ifd + 2 + i * 12;
      if (t.getUint16(p, le) === 0xb002) t.setUint32(t.getUint32(p + 8, le) + 16 + 8, 0xffffffff, le);
    }
    expect(() => parseGainJPEG(encoded)).toThrow();
  });
  it('rejects unknown ISO versions and invalid metadata instead of inventing highlights', () => {
    expect(() => parseISO(new Uint8Array([0, 1, 0, 0, 64]))).toThrow(/version/);
    expect(() => validateMetadata({ ...metadata, gamma: rgb(0) })).toThrow();
    expect(() => validateMetadata({ ...metadata, gainMapMax: rgb(Infinity) })).toThrow();
    expect(() => validateMetadata({ ...metadata, gainMapMin: rgb(-1) })).toThrow();
    expect(() => validateMetadata({ ...metadata, gainMapMax: rgb(9) })).toThrow();
    expect(() => validateMetadata({ ...metadata, gainMapMax: rgb(0) })).toThrow();
    expect(() => validateMetadata({ ...metadata, offsetSdr: rgb(-0.01) })).toThrow();
    expect(() => validateMetadata({ ...metadata, hdrCapacityMax: 0 })).toThrow();
    expect(validateMetadata({ ...metadata, gainMapMax: [2, 0, 0] }).gainMapMax).toEqual([2, 0, 0]);
  });
});
describe('gain-map normalization and attenuation', () => {
  it('normalizes different source ranges and gamma to the same log2 range', () => {
    expect(normalizeGain(.5, 0, metadata)).toBeCloseTo(1 / COMMON_STOPS);
    expect(normalizeGain(.25, 0, { ...metadata, gamma: rgb(2) })).toBeCloseTo(1 / COMMON_STOPS);
    expect(normalizeGain(.25, 0, { ...metadata, gainMapMax: rgb(4) })).toBeCloseTo(1 / COMMON_STOPS);
  });
  it('accounts for source black offsets in linear light without blowing up dark pixels', () => {
    const withLargeOffset = { ...metadata, offsetSdr: rgb(.1), offsetHdr: rgb(.1) };
    const norm = normalizeGain(1, 0, withLargeOffset, .5);
    expect(norm).toBeCloseTo(Math.log2((2.3 + OUTPUT_OFFSET) / (.5 + OUTPUT_OFFSET)) / COMMON_STOPS);
    // Round-trip back through outputMetadata matches the exact linear HDR value.
    expect(decodeGainChannel(norm, 0, outputMetadata, .5)).toBeCloseTo(2.3, 6);
    // Standard 1/64 offset on a dark pixel (sdr=0 or near-black) must preserve the 2-stop gain, not blow up to 8 stops.
    expect(normalizeGain(1, 0, metadata, 0)).toBeCloseTo(2 / COMMON_STOPS);
    expect(normalizeGain(.1, 0, metadata, 0)).toBeCloseTo(.2 / COMMON_STOPS);
    expect(normalizeGain(.25, 0, metadata, .001)).toBeCloseTo(.5 / COMMON_STOPS);
    // Zero-offset source on pure black produces zero gain (no blowup).
    expect(normalizeGain(1, 0, { ...metadata, offsetSdr: rgb(0), offsetHdr: rgb(0) }, 0)).toBe(0);
  });
  it('collapses multichannel RGB gain maps consistently into single-channel luminance gain', () => {
    // Neutral highlight preserves exact stops.
    expect(normalizeGainRGB([1, 1, 1], metadata, [1, 1, 1])).toBeCloseTo(2 / COMMON_STOPS);
    // Pure red highlight keeps almost full gain on red instead of diluting to 21%.
    const redGain = normalizeGainRGB([1, 0, 0], metadata, [1, 0, 0]);
    expect(redGain * COMMON_STOPS).toBeGreaterThan(1.9);
    expect(decodeGainChannel(redGain, 0, outputMetadata, 1)).toBeGreaterThan(3.8);
    // Bright green pixel with noisy dark-red channel does not falsely boost green.
    const greenWithRedNoise = normalizeGainRGB([1, 0, 0], metadata, [0, 1, 0]);
    expect(greenWithRedNoise * COMMON_STOPS).toBeLessThan(0.05);
  });
  it.each([0, .25, .5, 1])('attenuates log gain by an overlay alpha of %s', alpha => {
    expect(attenuateGain(.5, alpha)).toBe(.5 * (1 - alpha));
  });
  it('uses Apple piecewise headroom and Rec.709 gain rather than treating Apple data as log gain', () => {
    expect(appleHeadroom(0, 0)).toBeCloseTo(2 ** 1.8);
    expect(appleHeadroom(1, 0)).toBe(8);
    expect(appleHeadroom(0, 1)).toBeCloseTo(2 ** 1.5);
    expect(appleHeadroom(1, 1)).toBe(4);
    expect(appleGain(0, 4)).toBe(0);
    expect(appleGain(1, 4)).toBeCloseTo(2 / COMMON_STOPS);
    expect(appleGain(.5, 4)).toBeLessThan(1 / COMMON_STOPS);
    expect(appleGain(1, 4, 0)).toBe(0);
    expect(decodeGainChannel(appleGain(1, 4, 1), 0, outputMetadata, 1)).toBeCloseTo(4, 6);
  });
});
function makerNote(le: boolean, rational: boolean) {
  const bytes = new Uint8Array(80), v = new DataView(bytes.buffer);
  bytes.set(new TextEncoder().encode('Apple iOS\0')); bytes.set(new TextEncoder().encode(le ? 'II' : 'MM'), 12);
  v.setUint16(14, 2, le);
  for (const [i, tag] of [0x21, 0x30].entries()) {
    const p = 16 + i * 12; v.setUint16(p, tag, le); v.setUint16(p + 2, rational ? 10 : 11, le); v.setUint32(p + 4, 1, le);
    if (rational) { v.setUint32(p + 8, 48 + i * 8, le); v.setInt32(48 + i * 8, i === 0 ? 1 : 0, le); v.setInt32(52 + i * 8, 1, le); }
    else v.setFloat32(p + 8, i === 0 ? 1 : 0, le);
  }
  return bytes;
}
describe('Apple MakerNote and orientation', () => {
  it.each([true, false])('extracts headroom with little endian = %s', le => {
    expect(readAppleHeadroom(makerNote(le, false))).toBe(8);
    expect(readAppleHeadroom(makerNote(le, true))).toBe(8);
  });
  it('rejects missing and truncated headroom data', () => {
    expect(() => readAppleHeadroom(new Uint8Array(32))).toThrow(/missing/);
    expect(() => readAppleHeadroom(makerNote(false, true).subarray(0, 40))).toThrow();
  });
  it('rotates and mirrors auxiliary pixels without swapping highlight locations', () => {
    const data = new Uint8ClampedArray([1, 0, 0, 255, 2, 0, 0, 255, 3, 0, 0, 255, 4, 0, 0, 255, 5, 0, 0, 255, 6, 0, 0, 255]);
    const input = { width: 3, height: 2, data };
    const right = orientPixels(input, 6);
    expect([right.width, right.height]).toEqual([2, 3]);
    expect([...right.data.filter((_, i) => i % 4 === 0)]).toEqual([4, 1, 5, 2, 6, 3]);
    expect(orientPixels(right, 8)).toEqual(input);
    expect([...orientPixels(input, 2).data.filter((_, i) => i % 4 === 0)]).toEqual([3, 2, 1, 6, 5, 4]);
  });
});

describe('Apple HEIC auxiliary extraction', () => {
  it.each([1, 6])('decodes a tiny ImageIO-generated auxiliary map, orientation %s', async orientation => {
    const { readFile } = await import('node:fs/promises');
    const { extractAppleHEIF } = await import('./heif');
    const file = await readFile(`src/test/fixtures/hdr/apple-gain-${orientation}.heic`);
    const gain = await extractAppleHEIF(new Uint8Array(file));
    expect(gain).not.toBeNull();
    expect([gain!.width, gain!.height]).toEqual(orientation === 1 ? [16, 12] : [12, 16]);
    const sample = (x: number, y: number) => gain!.data[(y * gain!.width + x) * 4];
    expect(sample(0, 0)).toBeLessThan(3);
    expect(sample(gain!.width - 1, gain!.height - 1)).toBeCloseTo(96, 0);
  });
});
