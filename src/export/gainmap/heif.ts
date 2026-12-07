import { orientPixels } from './orientation';
import { readAppleHeadroom } from './apple';
import { appleGain, MAX_PIXELS, UnsupportedHDRInput } from './metadata';

interface Pointer { $$: { ptr: number } }
interface HeifImage { handle: Pointer; is_primary(): boolean; free(): void }
interface HeifDecoder { decoder: Pointer; decode(bytes: Uint8Array): HeifImage[] }
interface Module {
  HEAPU8: Uint8Array; HEAPU32: Uint32Array;
  HeifDecoder: new () => HeifDecoder;
  _heif_decode_image(error: number, handle: number, out: number, colorspace: number, chroma: number, options: number): void;
  _heif_image_get_plane_readonly(image: number, channel: number, stride: number): number;
  _heif_image_get_width(image: number, channel: number): number;
  _heif_image_get_height(image: number, channel: number): number;
  _malloc(size: number): number; _free(ptr: number): void;
  _heif_context_get_primary_image_ID(error: number, context: number, out: number): void;
  _heif_image_handle_get_width(handle: number): number; _heif_image_handle_get_height(handle: number): number;
  _heif_item_get_transformation_properties(context: number, id: number, ptr: number, count: number): number;
  _heif_item_get_property_type(context: number, id: number, property: number): number;
  _heif_item_get_property_transform_rotation_ccw(context: number, id: number, property: number): number;
  _heif_item_get_property_transform_mirror(context: number, id: number, property: number): number;
  _heif_context_free(ptr: number): void; _heif_image_release(ptr: number): void; _heif_image_handle_release(ptr: number): void;
  _heif_image_handle_get_number_of_auxiliary_images(handle: number, filter: number): number;
  _heif_image_handle_get_list_of_auxiliary_image_IDs(handle: number, filter: number, ptr: number, count: number): number;
  _heif_image_handle_get_auxiliary_image_handle(error: number, handle: number, id: number, out: number): void;
  _heif_image_handle_get_auxiliary_type(error: number, handle: number, out: number): void;
  _heif_image_handle_release_auxiliary_type(handle: number, out: number): void;
  _heif_image_handle_get_number_of_metadata_blocks(handle: number, filter: number): number;
  _heif_image_handle_get_list_of_metadata_block_IDs(handle: number, filter: number, ptr: number, count: number): number;
  _heif_image_handle_get_metadata_size(handle: number, id: number): number;
  _heif_image_handle_get_metadata(error: number, handle: number, id: number, ptr: number): void;
  _heif_image_handle_get_metadata_type(handle: number, id: number): number;
}
export interface GainPixels { width: number; height: number; data: Uint8ClampedArray<ArrayBuffer> }
const BOX_META = 0x6d657461, BOX_IINF = 0x69696e66, BOX_INFE = 0x696e6665, TYPE_TMAP = 0x746d6170;
let libheifModule: Promise<Module> | null = null;

function readBox(view: DataView, pos: number, end: number): { type: number; dataStart: number; boxEnd: number } | null {
  if (pos < 0 || pos + 8 > end) return null;
  const size32 = view.getUint32(pos);
  const type = view.getUint32(pos + 4);
  let header = 8, size = size32;
  if (size32 === 0) size = end - pos;
  else if (size32 === 1) {
    if (pos + 16 > end) return null;
    const hi = view.getUint32(pos + 8), lo = view.getUint32(pos + 12);
    if (hi > 0x1fffff) return null;
    size = hi * 0x100000000 + lo;
    header = 16;
  }
  if (size < header || pos + size > end) return null;
  return { type, dataStart: pos + header, boxEnd: pos + size };
}
/** Bounded ISOBMFF meta/iinf/infe scan for ISO 21496-1 tone-map ('tmap') items. */
export function hasIsobmffTmap(bytes: Uint8Array): boolean {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const end = bytes.byteLength;
  for (let pos = 0, top = 0; pos < end && top < 256; top++) {
    const box = readBox(view, pos, end);
    if (!box) return false;
    pos = box.boxEnd;
    if (box.type !== BOX_META || box.dataStart + 4 > box.boxEnd) continue;
    for (let mpos = box.dataStart + 4, children = 0; mpos < box.boxEnd && children < 256; children++) {
      const child = readBox(view, mpos, box.boxEnd);
      if (!child) break;
      mpos = child.boxEnd;
      if (child.type !== BOX_IINF || child.dataStart + 6 > child.boxEnd) continue;
      const version = view.getUint8(child.dataStart);
      if (version !== 0 && child.dataStart + 8 > child.boxEnd) continue;
      const entryCount = version === 0 ? view.getUint16(child.dataStart + 4) : view.getUint32(child.dataStart + 4);
      const limit = Math.min(entryCount, 4096);
      let ipos = child.dataStart + (version === 0 ? 6 : 8);
      for (let i = 0; i < limit && ipos < child.boxEnd; i++) {
        const infe = readBox(view, ipos, child.boxEnd);
        if (!infe) break;
        ipos = infe.boxEnd;
        if (infe.type !== BOX_INFE || infe.dataStart + 4 > infe.boxEnd) continue;
        const infeVersion = view.getUint8(infe.dataStart);
        const typeOffset = infeVersion === 2 ? infe.dataStart + 8 : infeVersion === 3 ? infe.dataStart + 10 : -1;
        if (typeOffset >= 0 && typeOffset + 4 <= infe.boxEnd && view.getUint32(typeOffset) === TYPE_TMAP) return true;
      }
    }
  }
  return false;
}
function stringAt(m: Module, ptr: number) {
  if (!ptr || ptr < 0 || ptr >= m.HEAPU8.length) throw new Error('Invalid HEIF string.');
  const end = m.HEAPU8.indexOf(0, ptr);
  if (end < ptr || end - ptr > 1024) throw new Error('Invalid HEIF string.');
  return new TextDecoder().decode(m.HEAPU8.subarray(ptr, end));
}
async function pixels(m: Module, handle: number): Promise<GainPixels> {
  const handleWidth = m._heif_image_handle_get_width(handle);
  const handleHeight = m._heif_image_handle_get_height(handle);
  if (handleWidth < 1 || handleHeight < 1 || handleWidth * handleHeight > MAX_PIXELS) {
    throw new Error('HEIC gain map exceeds the decode limit.');
  }
  const scratch = m._malloc(20);
  if (!scratch) throw new Error('HEIC decoder ran out of memory.');
  let image = 0;
  try {
    // Emscripten returns heif_error via a hidden first pointer (12 bytes).
    // RGB=1, interleaved RGBA=11, interleaved channel=10 in libheif's C ABI.
    m._heif_decode_image(scratch, handle, scratch + 12, 1, 11, 0);
    if (m.HEAPU32[scratch / 4]) throw new Error('Could not decode the HEIC gain map.');
    image = m.HEAPU32[(scratch + 12) / 4];
    const width = m._heif_image_get_width(image, 10), height = m._heif_image_get_height(image, 10);
    if (width * height > MAX_PIXELS || width < 1 || height < 1) throw new Error('HEIC gain map exceeds the decode limit.');
    const plane = m._heif_image_get_plane_readonly(image, 10, scratch + 16), stride = m.HEAPU32[(scratch + 16) / 4];
    if (!plane || stride < width * 4) throw new Error('Invalid HEIC pixel plane.');
    const data = new Uint8ClampedArray(width * height * 4);
    for (let y = 0; y < height; y++) data.set(m.HEAPU8.subarray(plane + y * stride, plane + y * stride + width * 4), y * width * 4);
    return { width, height, data };
  } finally { if (image) m._heif_image_release(image); m._free(scratch); }
}
async function loadModule(): Promise<Module> {
  if (!libheifModule) {
    libheifModule = import('libheif-js/libheif-wasm/libheif-bundle.mjs')
      .then(({ default: factory }) => factory() as Promise<Module>)
      .catch((error) => { libheifModule = null; throw error; });
  }
  return libheifModule;
}
/** Run in a disposable worker: libheif and its embedded WASM never enter the initial bundle. */
export async function extractAppleHEIF(bytes: Uint8Array): Promise<GainPixels | null> {
  const m = await loadModule();
  const decoder = new m.HeifDecoder();
  let images: HeifImage[] = [];
  const allocations: number[] = [];
  const alloc = (n: number) => { const ptr = m._malloc(n); if (!ptr) throw new Error('HEIC decoder ran out of memory.'); allocations.push(ptr); return ptr; };
  const error = alloc(12), out = alloc(4);
  const check = () => { if (m.HEAPU32[error / 4]) throw new Error('Could not read HEIC auxiliary data.'); };
  try {
    images = decoder.decode(bytes);
    const primary = images.find(i => i.is_primary()) ?? images[0];
    if (!primary) throw new Error('Could not read the HEIC original.');
    const handle = primary.handle.$$.ptr;
    const context = decoder.decoder.$$.ptr;
    const count = m._heif_image_handle_get_number_of_auxiliary_images(handle, 0);
    if (count < 0 || count > 64) throw new Error('Invalid HEIC auxiliary count.');
    let unsupportedGainMap = false;
    if (count > 0) {
      const ids = alloc(count * 4);
      const actual = m._heif_image_handle_get_list_of_auxiliary_image_IDs(handle, 0, ids, count);
      for (let i = 0; i < actual; i++) {
        m.HEAPU32[out / 4] = 0;
        m._heif_image_handle_get_auxiliary_image_handle(error, handle, m.HEAPU32[ids / 4 + i], out); check();
        const aux = m.HEAPU32[out / 4];
        try {
          m.HEAPU32[out / 4] = 0;
          m._heif_image_handle_get_auxiliary_type(error, aux, out); check();
          let type: string;
          try { type = stringAt(m, m.HEAPU32[out / 4]); } finally { m._heif_image_handle_release_auxiliary_type(aux, out); }
          if (type !== 'urn:com:apple:photo:2020:aux:hdrgainmap') {
            if (/gainmap|hdr/i.test(type)) unsupportedGainMap = true;
            continue;
          }
          const auxMetadataCount = m._heif_image_handle_get_number_of_metadata_blocks(aux, 0);
          if (auxMetadataCount < 0 || auxMetadataCount > 128) throw new Error('Invalid HEIC gain-map metadata count.');
          const auxMetadataIds = alloc(Math.max(4, auxMetadataCount * 4));
          const auxActual = m._heif_image_handle_get_list_of_metadata_block_IDs(aux, 0, auxMetadataIds, auxMetadataCount);
          let version = false;
          for (let j = 0; j < auxActual; j++) {
            const id = m.HEAPU32[auxMetadataIds / 4 + j], size = m._heif_image_handle_get_metadata_size(aux, id);
            if (size < 1 || size > 4_000_000) throw new Error('HEIC gain-map metadata exceeds the decode limit.');
            const ptr = alloc(size); m._heif_image_handle_get_metadata(error, aux, id, ptr); check();
            version ||= /HDRGainMapVersion\s*(?:=|>)/.test(new TextDecoder().decode(m.HEAPU8.subarray(ptr, ptr + size)));
          }
          if (!version) throw new UnsupportedHDRInput('Apple HDR gain-map version metadata is missing.');
          const n = m._heif_image_handle_get_number_of_metadata_blocks(handle, 0);
          if (n < 0 || n > 128) throw new Error('Invalid HEIC metadata count.');
          const metaIds = alloc(Math.max(4, n * 4));
          const metaCount = m._heif_image_handle_get_list_of_metadata_block_IDs(handle, 0, metaIds, n);
          let headroom: number | undefined;
          for (let j = 0; j < metaCount; j++) {
            const id = m.HEAPU32[metaIds / 4 + j];
            if (stringAt(m, m._heif_image_handle_get_metadata_type(handle, id)) !== 'Exif') continue;
            const size = m._heif_image_handle_get_metadata_size(handle, id);
            if (size < 1 || size > 4_000_000) throw new Error('HEIC metadata exceeds the decode limit.');
            const ptr = alloc(size); m._heif_image_handle_get_metadata(error, handle, id, ptr); check();
            headroom = readAppleHeadroom(m.HEAPU8.slice(ptr, ptr + size));
          }
          if (!headroom) throw new UnsupportedHDRInput('Apple HDR headroom metadata is missing.');
          let result = await pixels(m, aux);
          // libheif applies an auxiliary item's own transforms. Apple also writes
          // files where only the primary item carries orientation: inherit it.
          const auxId = m.HEAPU32[ids / 4 + i];
          if (!m._heif_item_get_transformation_properties(context, auxId, 0, 0)) {
            m._heif_context_get_primary_image_ID(error, context, out); check();
            const primaryId = m.HEAPU32[out / 4];
            const transforms = m._heif_item_get_transformation_properties(context, primaryId, 0, 0);
            if (transforms < 0 || transforms > 16) throw new Error('Invalid HEIC transform count.');
            const props = alloc(Math.max(4, transforms * 4));
            m._heif_item_get_transformation_properties(context, primaryId, props, transforms);
            for (let j = 0; j < transforms; j++) {
              const prop = m.HEAPU32[props / 4 + j], type = m._heif_item_get_property_type(context, primaryId, prop);
              if (type === 0x69726f74) {
                const angle = m._heif_item_get_property_transform_rotation_ccw(context, primaryId, prop);
                result = orientPixels(result, angle === 90 ? 8 : angle === 180 ? 3 : angle === 270 ? 6 : 1);
              } else if (type === 0x696d6972) {
                result = orientPixels(result, m._heif_item_get_property_transform_mirror(context, primaryId, prop) === 1 ? 2 : 4);
              } else if (type === 0x636c6170) throw new UnsupportedHDRInput('HEIC auxiliary crop inheritance requires the optional Mac helper.');
            }
          }
          const bw = m._heif_image_handle_get_width(handle), bh = m._heif_image_handle_get_height(handle);
          if (Math.abs(result.width / result.height - bw / bh) > .05) throw new UnsupportedHDRInput('The HEIC gain map has a different aspect ratio. Use the optional Mac helper.');
          for (let p = 0; p < result.data.length; p += 4) {
            const value = Math.round(255 * appleGain(result.data[p] / 255, headroom));
            result.data[p] = result.data[p + 1] = result.data[p + 2] = value; result.data[p + 3] = 255;
          }
          return result;
        } finally { m._heif_image_handle_release(aux); }
      }
    }
    if (hasIsobmffTmap(bytes)) throw new UnsupportedHDRInput('ISO HEIC gain maps require the optional Mac helper.');
    if (unsupportedGainMap) throw new UnsupportedHDRInput('This HEIC gain-map type requires the optional Mac helper.');
    return null;
  } finally {
    for (const image of images) image.free();
    if (decoder.decoder) m._heif_context_free(decoder.decoder.$$.ptr);
    for (const ptr of allocations) m._free(ptr);
  }
}
