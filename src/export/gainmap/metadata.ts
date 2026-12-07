export type RGB = [number, number, number];
export interface GainMetadata {
  gainMapMin: RGB; gainMapMax: RGB; gamma: RGB; offsetSdr: RGB; offsetHdr: RGB;
  hdrCapacityMin: number; hdrCapacityMax: number;
}
export const COMMON_STOPS = 8;
export const OUTPUT_OFFSET = 1 / 64;
export const MAX_PIXELS = 48_000_000;
export const rgb = (v: number): RGB => [v, v, v];
export const outputMetadata: GainMetadata = {
  gainMapMin: rgb(0), gainMapMax: rgb(COMMON_STOPS), gamma: rgb(1),
  offsetSdr: rgb(OUTPUT_OFFSET), offsetHdr: rgb(OUTPUT_OFFSET), hdrCapacityMin: 0, hdrCapacityMax: COMMON_STOPS,
};
export class UnsupportedHDRInput extends Error {}
export class NoVisibleHDRError extends Error {
  base?: Blob;
  constructor(message = 'This slide has no visible HDR highlights. No SDR substitution was made.', base?: Blob) {
    super(message);
    this.base = base;
  }
}
export function validateMetadata(m: GainMetadata): GainMetadata {
  if (![...m.gainMapMin, ...m.gainMapMax, ...m.gamma, ...m.offsetSdr, ...m.offsetHdr, m.hdrCapacityMin, m.hdrCapacityMax].every(Number.isFinite)
    || m.gainMapMin.some(v => v < 0) || m.gamma.some(v => v <= 0) || m.offsetSdr.some(v => v < 0) || m.offsetHdr.some(v => v < 0)
    || m.gainMapMax.some((v, i) => v < m.gainMapMin[i] || v > COMMON_STOPS) || m.gainMapMax.every(v => v <= 0)
    || m.hdrCapacityMax <= m.hdrCapacityMin || m.hdrCapacityMin < 0) {
    throw new UnsupportedHDRInput('Unsupported HDR gain-map metadata. No SDR substitution was made.');
  }
  return m;
}
export const linear = (v: number) => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4;
/** Decode one gain-map channel into linear HDR light using the source metadata. */
export function decodeGainChannel(sample: number, channel: number, metadata: GainMetadata, sdr: number): number {
  const s = Math.min(1, Math.max(0, sample));
  const log = metadata.gainMapMin[channel] + (metadata.gainMapMax[channel] - metadata.gainMapMin[channel]) * (s > 0 ? s ** (1 / metadata.gamma[channel]) : 0);
  return Math.max(0, (sdr + metadata.offsetSdr[channel]) * 2 ** log - metadata.offsetHdr[channel]);
}
/** Convert to a shared log2 range using matching output offsets so dark pixels do not blow up. */
export function normalizeGain(sample: number, channel: number, metadata: GainMetadata, sdr = 1): number {
  const hdr = decodeGainChannel(sample, channel, metadata, sdr);
  const outLog = Math.log2(Math.max(1, (hdr + OUTPUT_OFFSET) / (sdr + OUTPUT_OFFSET)));
  return Math.min(1, Math.max(0, outLog / COMMON_STOPS));
}
/** Collapse an RGB gain sample to a single luminance-weighted log2 gain with matching output offsets. */
export function normalizeGainRGB(samples: RGB, metadata: GainMetadata, sdr: RGB): number {
  const hr = decodeGainChannel(samples[0], 0, metadata, sdr[0]);
  const hg = decodeGainChannel(samples[1], 1, metadata, sdr[1]);
  const hb = decodeGainChannel(samples[2], 2, metadata, sdr[2]);
  const sdrY = .2126 * sdr[0] + .7152 * sdr[1] + .0722 * sdr[2];
  const hdrY = .2126 * hr + .7152 * hg + .0722 * hb;
  const outLog = Math.log2(Math.max(1, (hdrY + OUTPUT_OFFSET) / (sdrY + OUTPUT_OFFSET)));
  return Math.min(1, Math.max(0, outLog / COMMON_STOPS));
}
export function attenuateGain(gain: number, overlayAlpha: number) { return gain * (1 - overlayAlpha); }
// https://developer.apple.com/documentation/appkit/applying-apple-hdr-effect-to-your-photos
export function appleHeadroom(maker33: number, maker48: number) {
  const stops = maker33 < 1 ? (maker48 <= .01 ? -20 * maker48 + 1.8 : -.101 * maker48 + 1.601)
    : (maker48 <= .01 ? -70 * maker48 + 3 : -.303 * maker48 + 2.303);
  return 2 ** Math.max(0, stops);
}
/** Apple's map is Rec.709 encoded linear gain, rather than logarithmic gain. */
export function appleGain(sample: number, headroom: number, sdr?: number) {
  const value = sample < .081 ? sample / 4.5 : ((sample + .099) / 1.099) ** (1 / .45);
  const gain = 1 + (headroom - 1) * value;
  const ratio = sdr === undefined ? gain : (sdr * gain + OUTPUT_OFFSET) / (sdr + OUTPUT_OFFSET);
  return Math.min(1, Math.max(0, Math.log2(Math.max(1, ratio)) / COMMON_STOPS));
}
