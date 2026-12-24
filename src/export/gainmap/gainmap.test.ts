// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { encodeGainJPEG, parseGainJPEG, parseISO, parseXMP } from './jpeg';
import { appleGain, appleHeadroom, attenuateGain, COMMON_STOPS, decodeGainChannel, normalizeGain, normalizeGainRGB, OUTPUT_OFFSET, outputMetadata, rgb, UnsupportedHDRInput, validateMetadata } from './metadata';
import { readAppleHeadroom } from './apple';
import { exifOrientation, exifOrientationTag, orientPixels } from './orientation';
import { hasIsobmffTmap } from './heif';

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
  it('treats non-HDR auxiliary images (depth/alpha/matte) as SDR and rejects unknown HDR auxiliaries', async () => {
    const { readFile } = await import('node:fs/promises');
    const { extractAppleHEIF } = await import('./heif');
    const replaceUrn = (src: Uint8Array, replacement: string) => {
      const from = new TextEncoder().encode('urn:com:apple:photo:2020:aux:hdrgainmap');
      const to = new TextEncoder().encode(replacement);
      expect(to.length).toBe(from.length);
      const copy = src.slice();
      const idx = copy.findIndex((_, i) => from.every((b, j) => copy[i + j] === b));
      expect(idx).toBeGreaterThan(0);
      copy.set(to, idx);
      return copy;
    };
    const file = new Uint8Array(await readFile('src/test/fixtures/hdr/apple-gain-1.heic'));
    const withDepthAux = replaceUrn(file, 'urn:com:apple:photo:2020:aux:depthmatte');
    expect(await extractAppleHEIF(withDepthAux)).toBeNull();
    const withUnknownHdrAux = replaceUrn(file, 'urn:com:apple:photo:2020:aux:custom_hdr');
    await expect(extractAppleHEIF(withUnknownHdrAux)).rejects.toBeInstanceOf(UnsupportedHDRInput);
  });
  it('detects ISO tmap via bounded meta/iinf/infe parsing without scanning mdat', () => {
    const box = (type: string, body: Uint8Array) => {
      const out = new Uint8Array(8 + body.length), v = new DataView(out.buffer);
      v.setUint32(0, out.length); out.set(new TextEncoder().encode(type), 4); out.set(body, 8);
      return out;
    };
    const concat = (...parts: Uint8Array[]) => {
      const out = new Uint8Array(parts.reduce((s, p) => s + p.length, 0));
      let o = 0; for (const p of parts) { out.set(p, o); o += p.length; }
      return out;
    };
    const infe = (version: 2 | 3, itemType: string) => {
      const body = new Uint8Array(version === 2 ? 12 : 14);
      body[0] = version;
      body.set(new TextEncoder().encode(itemType), version === 2 ? 8 : 10);
      return box('infe', body);
    };
    const iinf = (entries: Uint8Array[]) => {
      const head = new Uint8Array(6); new DataView(head.buffer).setUint16(4, entries.length);
      return box('iinf', concat(head, ...entries));
    };
    const meta = (child: Uint8Array) => box('meta', concat(new Uint8Array(4), child));
    expect(hasIsobmffTmap(meta(iinf([infe(2, 'hvc1'), infe(2, 'tmap')])))).toBe(true);
    expect(hasIsobmffTmap(meta(iinf([infe(3, 'tmap')])))).toBe(true);
    expect(hasIsobmffTmap(meta(iinf([infe(2, 'hvc1')])))).toBe(false);
    // Raw 'tmap' bytes inside mdat must not falsely trigger tmap detection.
    expect(hasIsobmffTmap(concat(meta(iinf([infe(2, 'hvc1')])), box('mdat', new TextEncoder().encode('tmap'))))).toBe(false);
    // Truncated ISOBMFF buffers return false without throwing RangeError.
    expect(hasIsobmffTmap(new Uint8Array([0, 0, 0, 99, 0x6d, 0x65, 0x74, 0x61]))).toBe(false);
    expect(hasIsobmffTmap(new Uint8Array([0, 0, 0, 1, 0x6d, 0x65, 0x74, 0x61]))).toBe(false);
  });
});

function exifApp1(orientation?: number) {
  const count = orientation === undefined ? 1 : 2;
  const out = new Uint8Array(6 + 8 + 2 + count * 12);
  out.set(new TextEncoder().encode('Exif\0\0'));
  out.set(new TextEncoder().encode('MM'), 6);
  const v = new DataView(out.buffer, 6);
  v.setUint16(2, 42); v.setUint32(4, 8); v.setUint16(8, count);
  // Tag 0x0131 (Software)
  v.setUint16(10, 0x0131); v.setUint16(12, 2); v.setUint32(14, 1);
  if (orientation !== undefined) {
    v.setUint16(22, 0x0112); v.setUint16(24, 3); v.setUint32(26, 1); v.setUint16(30, orientation);
  }
  return out;
}
function withSegment(jpegBytes: Uint8Array, marker: number, payload: Uint8Array) {
  const seg = new Uint8Array(4 + payload.length), v = new DataView(seg.buffer);
  seg[0] = 255; seg[1] = marker; v.setUint16(2, payload.length + 2); seg.set(payload, 4);
  const out = new Uint8Array(jpegBytes.length + seg.length);
  out.set(jpegBytes.subarray(0, 2), 0); out.set(seg, 2); out.set(jpegBytes.subarray(2), 2 + seg.length);
  return out;
}

describe('untrusted metadata and container hardening', () => {
  it('never throws RangeError on truncated JPEG, ISO, EXIF and MakerNote buffers', () => {
    const assertNotRangeError = (fn: () => unknown) => {
      try { fn(); throw new Error('Expected failure'); } catch (e) { expect(e).not.toBeInstanceOf(RangeError); }
    };
    assertNotRangeError(() => parseGainJPEG(new Uint8Array([255, 216, 255])));
    assertNotRangeError(() => parseGainJPEG(new Uint8Array([255, 216, 255, 225])));
    assertNotRangeError(() => parseGainJPEG(new Uint8Array([255, 216, 255, 225, 0])));
    assertNotRangeError(() => parseISO(new Uint8Array(3)));
    assertNotRangeError(() => parseISO(new Uint8Array([0, 0, 0, 0, 64, 0, 0, 0])));
    assertNotRangeError(() => parseISO(new Uint8Array([0, 0, 0, 0, 64 | 8, 0, 0])));
    assertNotRangeError(() => exifOrientation(new Uint8Array([...new TextEncoder().encode('Exif\0\0'), 77, 77, 0])));
    assertNotRangeError(() => exifOrientation(new Uint8Array([...new TextEncoder().encode('Exif\0\0'), 77, 77, 0, 42, 0, 0, 0, 99])));
    assertNotRangeError(() => readAppleHeadroom(new TextEncoder().encode('Apple iOS\0\0\0MM')));
    const badRational = makerNote(false, true);
    new DataView(badRational.buffer).setUint32(16 + 8, 9999, false);
    assertNotRangeError(() => readAppleHeadroom(badRational));
  });
  it('requires GainMapMax and HDRCapacityMax in XMP and accepts dotted/hyphenated prefixes', () => {
    const base = 'xmlns:hdr.gm-1="http://ns.adobe.com/hdr-gain-map/1.0/"';
    expect(() => parseXMP(`<rdf:Description ${base} hdr.gm-1:Version="1.0" hdr.gm-1:HDRCapacityMax="2"/>`)).toThrow(/GainMapMax/);
    expect(() => parseXMP(`<rdf:Description ${base} hdr.gm-1:Version="1.0" hdr.gm-1:GainMapMax="2"/>`)).toThrow(/HDRCapacityMax/);
    const parsed = parseXMP(`<rdf:Description ${base} hdr.gm-1:GainMapMax="2.5" hdr.gm-1:HDRCapacityMax="2.5"/>`)!;
    expect(parsed.gainMapMax).toEqual(rgb(2.5));
    expect(parsed.hdrCapacityMax).toBe(2.5);
  });
  it('checks secondary EXIF specifically for tag 0x0112 before suppressing primary orientation', async () => {
    expect(exifOrientationTag(exifApp1())).toBeNull();
    expect(exifOrientationTag(exifApp1(6))).toBe(6);
    const primaryRotated = withSegment(tinyJPEG, 225, exifApp1(6));
    const secondaryNoOrientation = withSegment(tinyJPEG, 225, exifApp1());
    const encodedInherit = await encodeGainJPEG(blob(primaryRotated), blob(secondaryNoOrientation), 1, 1, metadata);
    expect(parseGainJPEG(encodedInherit)!.orientation).toBe(6);
    const secondaryWithOrientation = withSegment(tinyJPEG, 225, exifApp1(6));
    const encodedOwn = await encodeGainJPEG(blob(primaryRotated), blob(secondaryWithOrientation), 1, 1, metadata);
    expect(parseGainJPEG(encodedOwn)!.orientation).toBe(1);
  });
  it('skips non-gain-map and padded MPF entries on input while enforcing strict checks on output', async () => {
    const encoded = await encodeGainJPEG(blob(tinyJPEG), blob(tinyJPEG), 1, 1, metadata);
    const baseParsed = parseGainJPEG(encoded, { strict: true })!;
    // Build a 3-entry MPF: primary, padded thumbnail, padded gain map.
    const thumb = new Uint8Array([...tinyJPEG, 0, 0]);
    const paddedGain = new Uint8Array([...baseParsed.gain, 0, 0]);
    const mpfPayload = new Uint8Array(4 + 8 + 2 + 2 * 12 + 4 + 3 * 16);
    mpfPayload.set(new TextEncoder().encode('MPF\0'));
    mpfPayload.set(new TextEncoder().encode('MM'), 4);
    const mv = new DataView(mpfPayload.buffer, 4);
    mv.setUint16(2, 42); mv.setUint32(4, 8); mv.setUint16(8, 2);
    mv.setUint16(10, 0xb001); mv.setUint16(12, 4); mv.setUint32(14, 1); mv.setUint32(18, 3);
    const entriesOffset = 8 + 2 + 2 * 12 + 4;
    mv.setUint16(22, 0xb002); mv.setUint16(24, 7); mv.setUint32(26, 48); mv.setUint32(30, entriesOffset);
    const primary = withSegment(tinyJPEG, 226, mpfPayload);
    // Offset from MPF TIFF start (2 SOI + 4 APP2 header + 4 'MPF\0' = 10) to end of primary.
    const mpTiffStart = 10;
    const primaryWithEntries = primary.slice();
    const pv = new DataView(primaryWithEntries.buffer, mpTiffStart);
    pv.setUint32(entriesOffset + 4, primaryWithEntries.length);
    pv.setUint32(entriesOffset + 16 + 4, thumb.length);
    pv.setUint32(entriesOffset + 16 + 8, primaryWithEntries.length - mpTiffStart);
    pv.setUint32(entriesOffset + 32 + 4, paddedGain.length);
    pv.setUint32(entriesOffset + 32 + 8, primaryWithEntries.length + thumb.length - mpTiffStart);
    const combined = new Uint8Array(primaryWithEntries.length + thumb.length + paddedGain.length);
    combined.set(primaryWithEntries, 0);
    combined.set(thumb, primaryWithEntries.length);
    combined.set(paddedGain, primaryWithEntries.length + thumb.length);
    const parsed = parseGainJPEG(combined)!;
    expect(parsed.metadata.gainMapMax).toEqual(rgb(2));
    expect(() => parseGainJPEG(combined, { strict: true })).toThrow(/Invalid MPF image size/);
  });
  it('rejects oversized JPEG gain map dimensions before canvas allocation', async () => {
    // SOF0 declaring 8000 x 8000 (64 MP > 48 MP cap).
    const sof0 = new Uint8Array([8, 0x1f, 0x40, 0x1f, 0x40, 1, 1, 0x11, 0]);
    const oversizedGain = withSegment(tinyJPEG, 192, sof0);
    const encoded = await encodeGainJPEG(blob(tinyJPEG), blob(oversizedGain), 8000, 8000, metadata);
    expect(() => parseGainJPEG(encoded)).toThrow(/decode limit/);
  });
});
