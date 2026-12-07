/// <reference lib="webworker" />
import { extractAppleHEIF } from './heif';
import { UnsupportedHDRInput } from './metadata';
self.onmessage = async (event: MessageEvent<ArrayBuffer>) => {
  try {
    const result = await extractAppleHEIF(new Uint8Array(event.data));
    self.postMessage({ result }, result ? [result.data.buffer] : []);
  } catch (error) {
    self.postMessage({ error: error instanceof Error ? error.message : 'HEIC decoding failed.', unsupported: error instanceof UnsupportedHDRInput });
  }
};
