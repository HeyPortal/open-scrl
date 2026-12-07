import { exifOrientation } from './orientation';
import { rgb, validateMetadata, UnsupportedHDRInput, type GainMetadata, type RGB } from './metadata';

interface Segment { marker: number; data: Uint8Array; offset: number }
/** Walk JPEG markers, including stuffed bytes and restart markers in entropy data. */
function jpeg(bytes: Uint8Array, start = 0): { segments: Segment[]; end: number } {
  const segments: Segment[] = [];
  if (bytes[start] !== 255 || bytes[start + 1] !== 216) throw new Error('Invalid JPEG.');
  let p = start + 2;
  while (p < bytes.length) {
    if (bytes[p++] !== 255) continue;
    while (bytes[p] === 255) p++;
    const marker = bytes[p++];
    if (marker === 217) return { segments, end: p };
    if (marker === 0 || marker === 1 || (marker >= 208 && marker <= 216)) continue;
    const length = bytes[p] * 256 + bytes[p + 1];
    if (length < 2 || p + length > bytes.length) throw new Error('Truncated JPEG.');
    segments.push({ marker, data: bytes.subarray(p + 2, p + length), offset: p + 2 });
    p += length;
  }
  throw new Error('Incomplete JPEG.');
}
const text = (b: Uint8Array) => new TextDecoder().decode(b);
const ISO = 'urn:iso:std:iso:ts:21496:-1\0';
export function parseISO(data: Uint8Array): GainMetadata {
  const v = new DataView(data.buffer, data.byteOffset, data.byteLength);
  let p = 4;
  if (v.getUint16(0) !== 0) throw new UnsupportedHDRInput('Unsupported ISO gain-map version.');
  const flags = v.getUint8(p++);
  if (flags & 4 || !(flags & 64)) throw new UnsupportedHDRInput('Unsupported HDR base or alternate gain-map colour space.');
  const channels = flags & 128 ? 3 : 1;
  const common = flags & 8 ? v.getUint32(p) : undefined;
  if (common !== undefined) p += 4;
  const fraction = (signed = false) => {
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
function parseXMP(xml: string): GainMetadata | null {
  if (!xml.includes('http://ns.adobe.com/hdr-gain-map/1.0/')) return null;
  // Accept arbitrary namespace prefixes and scalar attributes or RDF channel arrays.
  const prefix = /xmlns:([\w]+)=["']http:\/\/ns.adobe.com\/hdr-gain-map\/1.0\/["']/.exec(xml)?.[1] ?? 'hdrgm';
  const field = (name: string) => {
    const attr = new RegExp(`${prefix}:${name}=["']([^"']+)["']`).exec(xml)?.[1];
    if (attr !== undefined) return [attr];
    const body = new RegExp(`<${prefix}:${name}[^>]*>([\\s\\S]*?)</${prefix}:${name}>`).exec(xml)?.[1];
    if (!body) return undefined;
    const items = [...body.matchAll(/<(?:\w+:)?li[^>]*>([^<]+)<\/(?:\w+:)?li>/g)].map(m => m[1]);
    return items.length ? items : [body.trim()];
  };
  if (field('BaseRenditionIsHDR')?.[0].toLowerCase() === 'true') throw new UnsupportedHDRInput('HDR-base JPEGs are not supported by the browser.');
  const vector = (name: string, fallback: number): RGB => {
    const values = field(name)?.map(Number) ?? [fallback];
    if (values.length !== 1 && values.length !== 3) throw new Error('Invalid gain-map channels.');
    return values.length === 1 ? rgb(values[0]) : values as RGB;
  };
  return validateMetadata({ gainMapMin: vector('GainMapMin', 0), gainMapMax: vector('GainMapMax', 1), gamma: vector('Gamma', 1), offsetSdr: vector('OffsetSDR', 1 / 64), offsetHdr: vector('OffsetHDR', 1 / 64), hdrCapacityMin: Number(field('HDRCapacityMin')?.[0] ?? 0), hdrCapacityMax: Number(field('HDRCapacityMax')?.[0] ?? 1) });
}
export interface GainJPEG { base: Uint8Array<ArrayBuffer>; gain: Uint8Array<ArrayBuffer>; metadata: GainMetadata; orientation: number }
export function parseGainJPEG(bytes: Uint8Array): GainJPEG | null {
  if (bytes[0] !== 255 || bytes[1] !== 216) return null;
  const primary = jpeg(bytes);
  const mpf = primary.segments.find(s => s.marker === 226 && text(s.data.subarray(0, 4)) === 'MPF\0');
  if (!mpf) return null;
  const t = mpf.data.subarray(4), view = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const le = text(t.subarray(0, 2)) === 'II';
  if (!le && text(t.subarray(0, 2)) !== 'MM') throw new Error('Invalid MPF byte order.');
  const u16 = (p: number) => view.getUint16(p, le), u32 = (p: number) => view.getUint32(p, le);
  const ifd = u32(4); let entries = 0, count = 0;
  for (let i = 0; i < u16(ifd); i++) {
    const p = ifd + 2 + i * 12;
    if (u16(p) === 0xb001) count = u32(p + 8);
    if (u16(p) === 0xb002) entries = u32(p + 8);
  }
  if (count < 2 || count > 64 || !entries) return null;
  for (let i = 1; i < count; i++) {
    const p = entries + i * 16, size = u32(p + 4), start = mpf.offset + 4 + u32(p + 8);
    if (start < primary.end || start + size > bytes.length || size < 4) throw new Error('Invalid MPF secondary image.');
    const secondary = jpeg(bytes, start);
    if (secondary.end !== start + size) throw new Error('Invalid MPF image size.');
    const iso = secondary.segments.find(s => s.marker === 226 && text(s.data.subarray(0, ISO.length)) === ISO);
    const metadata = iso ? parseISO(iso.data.subarray(ISO.length)) : parseXMP(secondary.segments.filter(s => s.marker === 225).map(s => text(s.data)).join('\n'));
    if (metadata) return { orientation: secondary.segments.some(s => s.marker === 225 && text(s.data.subarray(0, 6)) === 'Exif\0\0') ? 1 : exifOrientation(primary.segments.find(s => s.marker === 225 && text(s.data.subarray(0, 6)) === 'Exif\0\0')?.data ?? new Uint8Array()), base: bytes.slice(0, primary.end), gain: bytes.slice(start, secondary.end), metadata };
  }
  return null;
}
export async function encodeGainJPEG(base: Blob, gain: Blob, width: number, height: number, metadata: GainMetadata): Promise<Uint8Array<ArrayBuffer>> {
  const { encodeJPEGMetadata } = await import('@monogrid/gainmap-js/libultrahdr');
  return encodeJPEGMetadata({ ...metadata, sdr: { data: new Uint8Array(await base.arrayBuffer()), mimeType: 'image/jpeg', width, height }, gainMap: { data: new Uint8Array(await gain.arrayBuffer()), mimeType: 'image/jpeg', width, height } });
}
