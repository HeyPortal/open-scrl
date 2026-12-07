export interface Pixels { width: number; height: number; data: Uint8ClampedArray<ArrayBuffer> }
/** EXIF orientations, also used to apply inherited HEIF rotation/mirror to an auxiliary map. */
export function orientPixels(input: Pixels, orientation: number): Pixels {
  if (orientation <= 1 || orientation > 8) return input;
  const swap = orientation >= 5;
  const w = swap ? input.height : input.width, h = swap ? input.width : input.height;
  const data = new Uint8ClampedArray(w * h * 4);
  for (let y = 0; y < input.height; y++) for (let x = 0; x < input.width; x++) {
    let dx = x, dy = y;
    switch (orientation) {
      case 2: dx = w - 1 - x; break;
      case 3: dx = w - 1 - x; dy = h - 1 - y; break;
      case 4: dy = h - 1 - y; break;
      case 5: dx = y; dy = x; break;
      case 6: dx = w - 1 - y; dy = x; break;
      case 7: dx = w - 1 - y; dy = h - 1 - x; break;
      case 8: dx = y; dy = h - 1 - x; break;
    }
    const from = (y * input.width + x) * 4;
    data.set(input.data.subarray(from, from + 4), (dy * w + dx) * 4);
  }
  return { width: w, height: h, data };
}
export function exifOrientationTag(bytes: Uint8Array): number | null {
  if (bytes.length < 6 || new TextDecoder().decode(bytes.subarray(0, 6)) !== 'Exif\0\0') return null;
  const t = bytes.subarray(6);
  if (t.length < 8) throw new Error('Truncated EXIF header.');
  const v = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const le = t[0] === 73 && t[1] === 73;
  if (!le && !(t[0] === 77 && t[1] === 77)) throw new Error('Invalid EXIF orientation.');
  const p = v.getUint32(4, le);
  if (p + 2 > t.length) throw new Error('Truncated EXIF IFD.');
  const count = v.getUint16(p, le);
  if (count > 1024 || p + 2 + count * 12 > t.length) throw new Error('Truncated EXIF IFD.');
  for (let i = 0; i < count; i++) {
    const e = p + 2 + i * 12;
    if (v.getUint16(e, le) === 0x112) {
      if (v.getUint16(e + 2, le) !== 3 || v.getUint32(e + 4, le) !== 1) throw new Error('Invalid EXIF orientation type.');
      return v.getUint16(e + 8, le);
    }
  }
  return null;
}
export function exifOrientation(bytes: Uint8Array): number {
  return exifOrientationTag(bytes) ?? 1;
}
