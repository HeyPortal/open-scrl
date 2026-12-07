import { exifOrientation, exifOrientationTag } from './orientation';
import { MAX_PIXELS, rgb, validateMetadata, UnsupportedHDRInput, type GainMetadata, type RGB } from './metadata';

interface Segment { marker: number; data: Uint8Array; offset: number }
/** Walk JPEG markers, including stuffed bytes and restart markers in entropy data. */
function jpeg(bytes: Uint8Array, start = 0, limit = bytes.length): { segments: Segment[]; end: number } {
  const segments: Segment[] = [];
  if (start < 0 || start + 2 > limit || bytes[start] !== 255 || bytes[start + 1] !== 216) throw new Error('Invalid JPEG.');
  let p = start + 2;
  while (p < limit) {
    if (bytes[p++] !== 255) continue;
    while (p < limit && bytes[p] === 255) p++;
    if (p >= limit) throw new Error('Truncated JPEG.');
    const marker = bytes[p++];
    if (marker === 217) return { segments, end: p };
    if (marker === 0 || marker === 1 || (marker >= 208 && marker <= 216)) continue;
    if (p + 2 > limit) throw new Error('Truncated JPEG.');
    const length = (bytes[p] << 8) | bytes[p + 1];
    if (length < 2 || p + length > limit) throw new Error('Truncated JPEG.');
    segments.push({ marker, data: bytes.subarray(p + 2, p + length), offset: p + 2 });
    p += length;
  }
  throw new Error('Incomplete JPEG.');
}
const text = (b: Uint8Array) => new TextDecoder().decode(b);
const ISO = 'urn:iso:std:iso:ts:21496:-1\0';
export function parseISO(data: Uint8Array): GainMetadata {
  if (data.byteLength < 5) throw new Error('Truncated ISO gain-map metadata.');
  const v = new DataView(data.buffer, data.byteOffset, data.byteLength);
  let p = 4;
  if (v.getUint16(0) !== 0) throw new UnsupportedHDRInput('Unsupported ISO gain-map version.');
  const flags = v.getUint8(p++);
  if (flags & 4 || !(flags & 64)) throw new UnsupportedHDRInput('Unsupported HDR base or alternate gain-map colour space.');
  const channels = flags & 128 ? 3 : 1;
  let common: number | undefined;
  if (flags & 8) {
    if (p + 4 > data.byteLength) throw new Error('Truncated ISO gain-map metadata.');
    common = v.getUint32(p);
    p += 4;
  }
  const fraction = (signed = false) => {
    const need = common === undefined ? 8 : 4;
    if (p + need > data.byteLength) throw new Error('Truncated ISO gain-map metadata.');
    const n = signed ? v.getInt32(p) : v.getUint32(p); p += 4;
    const d = common ?? v.getUint32(p); if (common === undefined) p += 4;
    if (!d) throw new Error('Invalid ISO gain-map fraction.');
    return n / d;
  };
  const hdrCapacityMin = fraction(), hdrCapacityMax = fraction();
  const values: number[][] = [[], [], [], [], []];
  for (let i = 0; i < channels; i++) for (let j = 0; j < 5; j++) values[j].push(fraction(j !== 2));
  const triplet = (i: number): RGB => channels === 1 ? rgb(values[i][0]) : values[i] as RGB;
  return validateMetadata({ gainMapMin: triplet(0), gainMapMax: triplet(1), gamma: triplet(2), offsetSdr: triplet(3), offsetHdr: triplet(4), hdrCapacityMin, hdrCapacityMax });
}
export function parseXMP(xml: string): GainMetadata | null {
  if (!xml.includes('http://ns.adobe.com/hdr-gain-map/1.0/')) return null;
  // Accept arbitrary namespace prefixes (including '.' and '-') and scalar attributes or RDF channel arrays.
  const prefix = /xmlns:([\w.-]+)=["']http:\/\/ns\.adobe\.com\/hdr-gain-map\/1\.0\/["']/.exec(xml)?.[1] ?? 'hdrgm';
  const escaped = prefix.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const field = (name: string) => {
    const attr = new RegExp(`${escaped}:${name}=["']([^"']+)["']`).exec(xml)?.[1];
    if (attr !== undefined) return [attr];
    const body = new RegExp(`<${escaped}:${name}[^>]*>([\\s\\S]*?)</${escaped}:${name}>`).exec(xml)?.[1];
    if (!body) return undefined;
    const items = [...body.matchAll(/<(?:[\w.-]+:)?li[^>]*>([^<]+)<\/(?:[\w.-]+:)?li>/g)].map(m => m[1]);
    return items.length ? items : [body.trim()];
  };
  if (field('BaseRenditionIsHDR')?.[0].toLowerCase() === 'true') throw new UnsupportedHDRInput('HDR-base JPEGs are not supported by the browser.');
  const vector = (name: string, fallback?: number): RGB => {
    const raw = field(name);
    if (!raw) {
      if (fallback === undefined) throw new Error(`Missing ${name} in XMP gain-map metadata.`);
      return rgb(fallback);
    }
    const values = raw.map(Number);
    if (values.length !== 1 && values.length !== 3) throw new Error('Invalid gain-map channels.');
    return values.length === 1 ? rgb(values[0]) : values as RGB;
  };
  const capMaxRaw = field('HDRCapacityMax')?.[0];
  if (capMaxRaw === undefined) throw new Error('Missing HDRCapacityMax in XMP gain-map metadata.');
  return validateMetadata({ gainMapMin: vector('GainMapMin', 0), gainMapMax: vector('GainMapMax'), gamma: vector('Gamma', 1), offsetSdr: vector('OffsetSDR', 1 / 64), offsetHdr: vector('OffsetHDR', 1 / 64), hdrCapacityMin: Number(field('HDRCapacityMin')?.[0] ?? 0), hdrCapacityMax: Number(capMaxRaw) });
}
export interface GainJPEG { base: Uint8Array<ArrayBuffer>; gain: Uint8Array<ArrayBuffer>; metadata: GainMetadata; orientation: number }
function checkFrameDimensions(segments: Segment[]) {
  const sof = segments.find(s => s.marker >= 192 && s.marker <= 195 && s.data.length >= 5);
  if (!sof) return;
  const height = (sof.data[1] << 8) | sof.data[2], width = (sof.data[3] << 8) | sof.data[4];
  if (width > 0 && height > 0 && width * height > MAX_PIXELS) throw new Error('JPEG gain map exceeds the decode limit.');
}
export function parseGainJPEG(bytes: Uint8Array, options?: { strict?: boolean }): GainJPEG | null {
  const strict = Boolean(options?.strict);
  if (bytes.length < 2 || bytes[0] !== 255 || bytes[1] !== 216) return null;
  const primary = jpeg(bytes);
  const mpf = primary.segments.find(s => s.marker === 226 && s.data.length >= 4 && text(s.data.subarray(0, 4)) === 'MPF\0');
  if (!mpf) return null;
  const t = mpf.data.subarray(4);
  if (t.length < 8) throw new Error('Truncated MPF header.');
  const view = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const le = t[0] === 73 && t[1] === 73;
  if (!le && !(t[0] === 77 && t[1] === 77)) throw new Error('Invalid MPF byte order.');
  const u16 = (p: number) => { if (p < 0 || p + 2 > t.length) throw new Error('Truncated MPF data.'); return view.getUint16(p, le); };
  const u32 = (p: number) => { if (p < 0 || p + 4 > t.length) throw new Error('Truncated MPF data.'); return view.getUint32(p, le); };
  const ifd = u32(4); let entries = 0, count = 0;
  const tagCount = u16(ifd);
  if (tagCount > 1024) throw new Error('Invalid MPF IFD.');
  for (let i = 0; i < tagCount; i++) {
    const p = ifd + 2 + i * 12;
    const tag = u16(p);
    if (tag === 0xb001) count = u32(p + 8);
    if (tag === 0xb002) entries = u32(p + 8);
  }
  if (count < 2 || count > 64 || !entries) return null;
  if (entries + count * 16 > t.length) throw new Error('Truncated MPF entries.');
  const priExif = primary.segments.find(s => s.marker === 225 && s.data.length >= 6 && text(s.data.subarray(0, 6)) === 'Exif\0\0')?.data;
  for (let i = 1; i < count; i++) {
    const p = entries + i * 16, size = u32(p + 4), start = mpf.offset + 4 + u32(p + 8);
    if (start + size > bytes.length) throw new Error('Invalid MPF secondary image.');
    if (size < 4 || start < primary.end) {
      if (strict) throw new Error('Invalid MPF secondary image.');
      continue;
    }
    if (!strict && (bytes[start] !== 255 || bytes[start + 1] !== 216)) continue;
    let secondary: { segments: Segment[]; end: number };
    try {
      secondary = jpeg(bytes, start, start + size);
    } catch (error) {
      if (strict) throw error;
      continue;
    }
    if (strict && secondary.end !== start + size) throw new Error('Invalid MPF image size.');
    const iso = secondary.segments.find(s => s.marker === 226 && s.data.length >= ISO.length && text(s.data.subarray(0, ISO.length)) === ISO);
    const metadata = iso ? parseISO(iso.data.subarray(ISO.length)) : parseXMP(secondary.segments.filter(s => s.marker === 225).map(s => text(s.data)).join('\n'));
    if (metadata) {
      checkFrameDimensions(secondary.segments);
      const secExif = secondary.segments.find(s => s.marker === 225 && s.data.length >= 6 && text(s.data.subarray(0, 6)) === 'Exif\0\0')?.data;
      const orientation = secExif && exifOrientationTag(secExif) !== null ? 1 : (priExif ? exifOrientation(priExif) : 1);
      return { orientation, base: bytes.slice(0, primary.end), gain: bytes.slice(start, secondary.end), metadata };
    }
  }
  return null;
}
export async function encodeGainJPEG(base: Blob, gain: Blob, width: number, height: number, metadata: GainMetadata): Promise<Uint8Array<ArrayBuffer>> {
  const { encodeJPEGMetadata } = await import('@monogrid/gainmap-js/libultrahdr');
  return encodeJPEGMetadata({ ...metadata, sdr: { data: new Uint8Array(await base.arrayBuffer()), mimeType: 'image/jpeg', width, height }, gainMap: { data: new Uint8Array(await gain.arrayBuffer()), mimeType: 'image/jpeg', width, height } });
}
