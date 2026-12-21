import { compileScene } from '@/core/scene/compileScene';
import { getSlideViewport } from '@/core/document/coordinates';
import { clipRange } from '@/core/document/trim';
import type { AssetMeta, ProjectDocumentV2 } from '@/types';

/** A slide with a GIF or video exports as an MP4 at least this long; shorter clips loop. */
export const MIN_SLIDE_SECONDS = 3;
export const MAX_SLIDE_SECONDS = 60;

type MediaDescriptor = Pick<AssetMeta, 'id' | 'mediaKind' | 'mime'>;

export function getMediaKind(asset: Pick<MediaDescriptor, 'mediaKind' | 'mime'>) {
  return asset.mediaKind
    ?? (asset.mime.startsWith('video/') ? 'video' : asset.mime === 'image/gif' ? 'gif' : 'image');
}

export function isAnimatedMedia(asset: Pick<MediaDescriptor, 'mediaKind' | 'mime'>) {
  return getMediaKind(asset) !== 'image';
}

/** Plays or pauses a preview video. Pausing returns to `start`, the first frame of its clip. */
export async function setVideoElementPlaying(video: HTMLVideoElement, playing: boolean, start = 0) {
  if (playing) {
    await video.play().catch(() => undefined);
    return;
  }
  video.pause();
  if (video.readyState >= HTMLMediaElement.HAVE_METADATA) video.currentTime = start;
}

/**
 * Keeps a playing video inside `range`, jumping back to its start at the end. `range` is read
 * live, so a trimmer can move it during playback. Returns a cleanup function.
 */
export function loopVideoClip(video: HTMLVideoElement, range: () => { start: number; end: number }) {
  let frame = 0;
  const check = () => {
    frame = requestAnimationFrame(check);
    if (video.seeking || video.paused && !video.ended) return;
    const { start, end } = range();
    if (!video.ended && video.currentTime >= start - 0.05 && video.currentTime < end) return;
    video.currentTime = start;
    // Reaching the end of the file stops playback, unlike reaching an earlier trim point.
    if (video.ended) void video.play().catch(() => undefined);
  };
  check();
  return () => cancelAnimationFrame(frame);
}

export function getAnimatedAssetIdsForSlide(
  doc: ProjectDocumentV2,
  slideId: string,
  assets: MediaDescriptor[],
) {
  const viewport = getSlideViewport(doc, slideId);
  if (!viewport) return [];
  const metadata = new Map(assets.map((asset) => [asset.id, asset]));
  const ids = compileScene(doc, viewport).flatMap(({ layer }) => {
    if (layer.kind !== 'image' || !layer.assetId) return [];
    const asset = metadata.get(layer.assetId);
    return asset && isAnimatedMedia(asset) ? [asset.id] : [];
  });
  return [...new Set(ids)];
}

export function slideHasAnimatedMedia(
  doc: ProjectDocumentV2,
  slideId: string,
  assets: MediaDescriptor[],
) {
  return getAnimatedAssetIdsForSlide(doc, slideId, assets).length > 0;
}

/** Seconds a slide plays for when exported: its longest clip after trimming, within the export's limits. */
export function slideVideoDuration(
  doc: ProjectDocumentV2,
  slideId: string,
  asset: (id: string) => (MediaDescriptor & Pick<AssetMeta, 'duration'>) | undefined,
) {
  const viewport = getSlideViewport(doc, slideId);
  let duration = MIN_SLIDE_SECONDS;
  for (const { layer } of viewport ? compileScene(doc, viewport) : []) {
    const meta = layer.kind === 'image' && layer.assetId ? asset(layer.assetId) : undefined;
    if (layer.kind !== 'image' || !meta || !isAnimatedMedia(meta)) continue;
    duration = Math.max(duration, getMediaKind(meta) === 'video' ? clipRange(layer.trim, meta.duration).length : meta.duration || 0);
  }
  return Math.min(MAX_SLIDE_SECONDS, duration);
}
