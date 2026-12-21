import { getAssetUrl } from '@/lib/assets';

const SEEK_TIMEOUT_MS = 4000;
const POSTER_EDGE = 640;
const MAX_POSTERS = 24;

/**
 * Draws a video's frames at `times` (seconds), in order, through one hidden element. Stops
 * quietly when `signal` aborts; rejects when the browser can't open the file.
 */
export async function drawVideoFrames(
  url: string,
  times: (duration: number) => number[],
  draw: (video: HTMLVideoElement, index: number) => void,
  signal?: AbortSignal,
) {
  const video = document.createElement('video');
  video.muted = true;
  video.playsInline = true;
  video.preload = 'auto';
  video.src = url;
  try {
    await new Promise<void>((resolve, reject) => {
      video.onloadeddata = () => resolve();
      video.onerror = () => reject(new Error('This browser could not read the video.'));
      signal?.addEventListener('abort', () => resolve(), { once: true });
    });
    if (signal?.aborted) return;
    for (const [index, time] of times(video.duration).entries()) {
      // The very end of a file has no frame to show.
      const target = Math.max(0, Number.isFinite(video.duration) ? Math.min(time, video.duration - 0.05) : time);
      if (Math.abs(video.currentTime - target) > 1e-3) {
        await new Promise<void>((resolve) => {
          const done = () => { window.clearTimeout(timer); video.removeEventListener('seeked', done); resolve(); };
          const timer = window.setTimeout(done, SEEK_TIMEOUT_MS);
          video.addEventListener('seeked', done);
          video.currentTime = target;
        });
      }
      if (signal?.aborted) return;
      draw(video, index);
    }
  } finally {
    video.removeAttribute('src');
    video.load();
  }
}

const posters = new Map<string, Promise<HTMLCanvasElement | null>>();

/** The frame a trimmed clip opens on, for stills of that clip. Null when it can't be read. */
export function videoPosterAt(assetId: string, seconds: number): Promise<HTMLCanvasElement | null> {
  const key = `${assetId}@${seconds}`;
  const cached = posters.get(key);
  if (cached) {
    posters.delete(key);
    posters.set(key, cached);
    return cached;
  }
  const work = (async () => {
    const url = await getAssetUrl(assetId);
    if (!url) return null;
    let poster: HTMLCanvasElement | null = null;
    await drawVideoFrames(url, () => [seconds], (video) => {
      const scale = Math.min(1, POSTER_EDGE / Math.max(video.videoWidth, video.videoHeight));
      const canvas = document.createElement('canvas');
      canvas.width = Math.max(1, Math.round(video.videoWidth * scale));
      canvas.height = Math.max(1, Math.round(video.videoHeight * scale));
      canvas.getContext('2d')?.drawImage(video, 0, 0, canvas.width, canvas.height);
      poster = canvas;
    });
    return poster;
  })().catch(() => null);
  posters.set(key, work);
  // A failed read may be temporary, so let the next request try again.
  void work.then((poster) => { if (!poster && posters.get(key) === work) posters.delete(key); });
  if (posters.size > MAX_POSTERS) posters.delete(posters.keys().next().value!);
  return work;
}
