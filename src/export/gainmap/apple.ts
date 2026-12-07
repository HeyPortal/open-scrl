import { appleHeadroom, UnsupportedHDRInput } from './metadata';

/** Apple MakerNote offsets are relative to the Apple iOS header, not the EXIF TIFF. */
export function readAppleHeadroom(exif: Uint8Array): number {
  const signature = new TextEncoder().encode('Apple iOS\0');
  const start = exif.findIndex((_, i) => signature.every((b, j) => exif[i + j] === b));
  if (start < 0) throw new UnsupportedHDRInput('Apple HDR headroom metadata is missing. No SDR substitution was made.');
  const bytes = exif.subarray(start);
  if (bytes.length < 16) throw new Error('Truncated Apple MakerNote.');
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const order = String.fromCharCode(bytes[12], bytes[13]);
  if (order !== 'MM' && order !== 'II') throw new Error('Invalid Apple MakerNote byte order.');
  const le = order === 'II';
  const values = new Map<number, number>();
  const count = view.getUint16(14, le);
  if (count > 1024 || 16 + count * 12 > bytes.length) throw new Error('Truncated Apple MakerNote.');
  for (let i = 0; i < count; i++) {
    const p = 16 + i * 12, tag = view.getUint16(p, le), type = view.getUint16(p + 2, le);
    if (tag !== 0x21 && tag !== 0x30) continue;
    if (view.getUint32(p + 4, le) !== 1) throw new Error('Invalid Apple HDR metadata count.');
    let value: number;
    if (type === 11) value = view.getFloat32(p + 8, le);
    else if (type === 5 || type === 10) {
      const offset = view.getUint32(p + 8, le);
      if (offset + 8 > bytes.length) throw new Error('Truncated Apple MakerNote rational.');
      const n = type === 10 ? view.getInt32(offset, le) : view.getUint32(offset, le);
      const d = type === 10 ? view.getInt32(offset + 4, le) : view.getUint32(offset + 4, le);
      if (!d) throw new Error('Invalid Apple HDR headroom.');
      value = n / d;
    } else throw new UnsupportedHDRInput('Unsupported Apple HDR metadata type.');
    if (!Number.isFinite(value)) throw new Error('Invalid Apple HDR headroom.');
    values.set(tag, value);
  }
  if (!values.has(0x21) || !values.has(0x30)) throw new UnsupportedHDRInput('Apple HDR headroom tags are missing. No SDR substitution was made.');
  const headroom = appleHeadroom(values.get(0x21)!, values.get(0x30)!);
  if (!Number.isFinite(headroom) || headroom > 256) throw new UnsupportedHDRInput('Apple HDR headroom exceeds the browser gain-map range. No SDR substitution was made.');
  return headroom;
}
