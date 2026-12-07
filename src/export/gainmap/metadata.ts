export type RGB = [number, number, number];
export interface GainMetadata {
  gainMapMin: RGB; gainMapMax: RGB; gamma: RGB; offsetSdr: RGB; offsetHdr: RGB;
  hdrCapacityMin: number; hdrCapacityMax: number;
}
export const COMMON_STOPS = 8;
export const rgb = (v: number): RGB => [v, v, v];
export const outputMetadata: GainMetadata = {
  gainMapMin: rgb(0), gainMapMax: rgb(COMMON_STOPS), gamma: rgb(1),
  offsetSdr: rgb(0), offsetHdr: rgb(0), hdrCapacityMin: 0, hdrCapacityMax: COMMON_STOPS,
};
export class UnsupportedHDRInput extends Error {}
export function validateMetadata(m: GainMetadata): GainMetadata {
  if (![...m.gainMapMin, ...m.gainMapMax, ...m.gamma, ...m.offsetSdr, ...m.offsetHdr, m.hdrCapacityMin, m.hdrCapacityMax].every(Number.isFinite)
    || m.gainMapMin.some(v => v < 0) || m.gamma.some(v => v <= 0) || m.gainMapMax.some((v, i) => v < m.gainMapMin[i] || v > COMMON_STOPS)
    || m.hdrCapacityMax <= m.hdrCapacityMin || m.hdrCapacityMin < 0) {
    throw new UnsupportedHDRInput('Unsupported HDR gain-map metadata. No SDR substitution was made.');
  }
  return m;
}
export const linear = (v: number) => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4;
/** Convert to a shared log2 range, including the source's gamma and black offsets. */
export function normalizeGain(sample: number, channel: number, metadata: GainMetadata, sdr = 1): number {
  const log = metadata.gainMapMin[channel] + (metadata.gainMapMax[channel] - metadata.gainMapMin[channel]) * sample ** (1 / metadata.gamma[channel]);
  const hdr = (sdr + metadata.offsetSdr[channel]) * 2 ** log - metadata.offsetHdr[channel];
  return Math.min(1, Math.max(0, Math.log2(Math.max(1, hdr / Math.max(sdr, 1e-6))) / COMMON_STOPS));
}
export function attenuateGain(gain: number, overlayAlpha: number) { return gain * (1 - overlayAlpha); }
// https://developer.apple.com/documentation/appkit/applying-apple-hdr-effect-to-your-photos
export function appleHeadroom(maker33: number, maker48: number) {
  const stops = maker33 < 1 ? (maker48 <= .01 ? -20 * maker48 + 1.8 : -.101 * maker48 + 1.601)
    : (maker48 <= .01 ? -70 * maker48 + 3 : -.303 * maker48 + 2.303);
  return 2 ** Math.max(0, stops);
}
/** Apple's map is Rec.709 encoded linear gain, rather than logarithmic gain. */
export function appleGain(sample: number, headroom: number) {
  const value = sample < .081 ? sample / 4.5 : ((sample + .099) / 1.099) ** (1 / .45);
  return Math.log2(1 + (headroom - 1) * value) / COMMON_STOPS;
}
