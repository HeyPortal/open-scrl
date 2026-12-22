import { canvasTheme } from './canvasTheme';
import { useEffect, useRef, useState } from 'react';
import { Group, Line, Shape, Text } from 'react-konva';
import Konva from 'konva';
import type { AssetMeta, ImageLayer } from '@/types';
import { getAsset, getAssetMetadata, getAssetThumbUrl, getAssetUrl } from '@/lib/assets';
import { imageResourceManager, type ImageLease } from '@/render/resources/ImageResourceManager';
import { maskPath } from '@/render/paint/masks';
import { paintImageContent, paintLayerShadow, type PaintMedia } from '@/render/paint/layers';
import { getMediaKind, loopVideoClip, setVideoElementPlaying } from '@/lib/media';
import { clipRange } from '@/core/document/trim';
import { videoPosterAt } from '@/lib/videoFrames';
import { useEditorSession } from '@/editor/sessionStore';
import { useExport } from '@/editor/exportStore';
import { SelectionOutline } from './SelectionOutline';
import {
  createAnimatedGifCanvas,
  setAnimatedGifCanvasPlaying,
  stopAnimatedGifCanvas,
} from '@/lib/gif';

const NAVIGATION_IMAGE_EDGE = 512;
const EDITOR_IMAGE_TIERS = [NAVIGATION_IMAGE_EDGE, 1024, 2048, 4096] as const;
const DETAIL_UPGRADE_DELAY_MS = 400;

type DrawableImage = HTMLImageElement | HTMLVideoElement | HTMLCanvasElement | ImageBitmap;

function loadImage(url: string) {
  return new Promise<HTMLImageElement>((resolve, reject) => {
    const image = new Image();
    image.onload = () => resolve(image);
    image.onerror = reject;
    image.src = url;
  });
}

function chooseEditorImageTier(layer: ImageLayer, renderScale: number) {
  const edge = Math.max(layer.width, layer.height) * renderScale * Math.max(1, layer.cropScale ?? 1);
  return EDITOR_IMAGE_TIERS.find((tier) => tier >= edge) ?? EDITOR_IMAGE_TIERS.at(-1)!;
}

interface Props {
  layer: ImageLayer;
  asset?: AssetMeta;
  activeSlide: boolean;
  selected: boolean;
  onSelect: (e: Konva.KonvaEventObject<MouseEvent | TouchEvent>) => void;
  onClick: () => void;
  onDblClick: () => void;
  outline?: boolean;
  onDragStart: (e: Konva.KonvaEventObject<DragEvent>) => void;
  onDragMove: (e: Konva.KonvaEventObject<DragEvent>) => void;
  onDragEnd: () => void;
  onTransform: (e: Konva.KonvaEventObject<Event>) => void;
  onTransformEnd: (e: Konva.KonvaEventObject<Event>) => void;
  groupRef: (n: Konva.Group | null) => void;
  renderScale: number;
  /** Mobile canvas: selects on tap or drag, not on touchstart, so a pinch never changes the selection. */
  touch?: boolean;
  /** Extra reach of the hit area on each side, in canvas units, so thin layers stay tappable. */
  hitPad?: { x: number; y: number };
  /** Canvas units per screen pixel; with `touch`, keeps the empty-frame hint readable when zoomed out. */
  pixel?: number;
}

export function ImageNode({ layer, asset, activeSlide, selected, onSelect, onClick, onDblClick, outline, onDragStart, onDragMove, onDragEnd, onTransform, onTransformEnd, groupRef, renderScale, touch, hitPad, pixel }: Props) {
  const [baseImg, setBaseImg] = useState<DrawableImage | null>(null);
  const [detailImg, setDetailImg] = useState<ImageBitmap | null>(null);
  const [detailEdge, setDetailEdge] = useState(NAVIGATION_IMAGE_EDGE);
  const [animated, setAnimated] = useState(false);
  const [missing, setMissing] = useState(false);
  const exporting = useExport((state) => state.exporting);
  // The trimmer plays the same video; one at a time is enough to decode.
  const trimming = useEditorSession((state) => state.overlay === 'trim');
  const playing = selected && !exporting && !trimming;
  const imageRef = useRef<Konva.Shape | null>(null);
  const idealEdge = chooseEditorImageTier(layer, renderScale);
  const requestedEdge = !activeSlide
    ? NAVIGATION_IMAGE_EDGE
    : selected
      ? idealEdge
      : Math.min(1024, idealEdge);
  const knownKind = asset ? getMediaKind(asset) : undefined;
  const loadAnimatedOriginal = selected && knownKind !== 'image';
  const clipStart = clipRange(layer.trim, asset?.duration).start;
  const clipEnd = clipRange(layer.trim, asset?.duration).end;
  const trimmed = !!layer.trim;
  const openAt = useRef(clipStart);
  useEffect(() => { openAt.current = clipStart; }, [clipStart]);
  // A playing clip moves its own playhead; only a still needs reloading when the trim changes.
  const posterStart = loadAnimatedOriginal ? 0 : clipStart;

  useEffect(() => {
    let cancelled = false;
    let video: HTMLVideoElement | null = null;
    let gifCanvas: HTMLCanvasElement | null = null;
    let baseLease: ImageLease | undefined;
    setBaseImg(null); setDetailImg(null); setDetailEdge(NAVIGATION_IMAGE_EDGE); setAnimated(false); setMissing(false);
    if (!layer.assetId) { setMissing(true); return; }
    const assetId = layer.assetId;

    Promise.resolve(asset ?? getAssetMetadata(assetId)).then(async (meta) => {
      if (cancelled || !meta) { if (!cancelled) setMissing(true); return; }
      const kind = getMediaKind(meta);
      setAnimated(kind !== 'image');
      if (kind !== 'image' && !loadAnimatedOriginal) {
        const frame = kind === 'video' && posterStart > 0 ? await videoPosterAt(assetId, posterStart) : null;
        if (cancelled) return;
        if (frame) { setBaseImg(frame); return; }
        const url = await getAssetThumbUrl(assetId); if (cancelled || !url) return;
        const thumbnail = await loadImage(url); if (!cancelled) setBaseImg(thumbnail);
        return;
      }
      if (kind === 'video') {
        const url = await getAssetUrl(assetId); if (cancelled || !url) return;
        video = document.createElement('video'); video.muted = true; video.loop = true; video.playsInline = true; video.preload = 'auto'; video.src = url;
        video.onloadeddata = () => { if (cancelled || !video) return; video.width = video.videoWidth; video.height = video.videoHeight; if (!openAt.current) { setBaseImg(video); return; } const loaded = video; loaded.addEventListener('seeked', () => { if (!cancelled) setBaseImg(loaded); }, { once: true }); loaded.currentTime = openAt.current; };
        video.onerror = () => { if (!cancelled) setMissing(true); };
        return;
      }
      if (kind === 'gif') {
        const asset = await getAsset(assetId); if (cancelled || !asset) return;
        gifCanvas = await createAnimatedGifCanvas(asset.blob, asset.width, asset.height, false);
        if (cancelled) { stopAnimatedGifCanvas(gifCanvas); return; }
        setBaseImg(gifCanvas); return;
      }
      baseLease = await imageResourceManager.acquire(assetId, NAVIGATION_IMAGE_EDGE, meta);
      if (cancelled) baseLease.release(); else setBaseImg(baseLease.bitmap);
    }).catch(() => { if (!cancelled) setMissing(true); });

    return () => {
      cancelled = true; video?.pause(); if (gifCanvas) stopAnimatedGifCanvas(gifCanvas);
      baseLease?.release();
    };
  }, [asset, layer.assetId, loadAnimatedOriginal, posterStart]);

  useEffect(() => {
    if (!animated || !baseImg) return;
    let stopLoop: (() => void) | undefined;
    if (baseImg instanceof HTMLVideoElement) {
      baseImg.loop = !trimmed;
      void setVideoElementPlaying(baseImg, playing, clipStart);
      if (playing && trimmed) stopLoop = loopVideoClip(baseImg, () => ({ start: clipStart, end: clipEnd }));
    } else if (baseImg instanceof HTMLCanvasElement) {
      setAnimatedGifCanvasPlaying(baseImg, playing, true);
    }
    if (!playing || !imageRef.current) return stopLoop;
    const animation = new Konva.Animation(() => undefined, imageRef.current.getLayer()); animation.start();
    return () => { animation.stop(); stopLoop?.(); };
  }, [animated, baseImg, playing, trimmed, clipStart, clipEnd]);

  useEffect(() => {
    if (requestedEdge <= detailEdge) { setDetailEdge(requestedEdge); return; }
    const timer = window.setTimeout(() => setDetailEdge(requestedEdge), DETAIL_UPGRADE_DELAY_MS);
    return () => window.clearTimeout(timer);
  }, [detailEdge, requestedEdge]);

  useEffect(() => {
    let cancelled = false;
    let detailLease: ImageLease | undefined;
    setDetailImg(null);
    if (animated || !layer.assetId || detailEdge <= NAVIGATION_IMAGE_EDGE) return;
    const assetId = layer.assetId;
    imageResourceManager.acquire(assetId, detailEdge, asset).then((lease) => {
      detailLease = lease;
      if (cancelled) lease.release(); else setDetailImg(lease.bitmap);
    }).catch(() => undefined);
    return () => { cancelled = true; detailLease?.release(); };
  }, [animated, asset, detailEdge, layer.assetId]);

  const img = detailImg ?? baseImg;
  const media: PaintMedia | null = img ? { source: img, width: img.width, height: img.height } : null;
  const hit = (context: Konva.Context, shape: Konva.Shape) => {
    context.beginPath();
    context.rect(-(hitPad?.x ?? 0), -(hitPad?.y ?? 0), layer.width + (hitPad?.x ?? 0) * 2, layer.height + (hitPad?.y ?? 0) * 2);
    context.closePath();
    context.fillStrokeShape(shape);
  };

  return <Group ref={groupRef} id={layer.id} name="layer" x={layer.x + layer.width / 2} y={layer.y + layer.height / 2} offsetX={layer.width / 2} offsetY={layer.height / 2} rotation={layer.rotation} opacity={layer.opacity} visible={layer.visible} draggable={!layer.locked} onMouseDown={onSelect} onTouchStart={touch ? undefined : onSelect} onTap={onSelect} onClick={onClick} onDblClick={onDblClick} onDblTap={onDblClick} onDragStart={onDragStart} onDragMove={onDragMove} onDragEnd={onDragEnd} onTransform={onTransform} onTransformEnd={onTransformEnd}>
    {media ? (
      <Shape ref={imageRef} width={layer.width} height={layer.height} perfectDrawEnabled={false} hitFunc={hit}
        sceneFunc={(context) => { const ctx = context._context; paintLayerShadow(ctx, layer, media); paintImageContent(ctx, layer, media); }} />
    ) : (
      <Shape width={layer.width} height={layer.height} hitFunc={hit}
        sceneFunc={(context) => {
          const ctx = context._context;
          const path = maskPath(layer.mask, layer.width, layer.height, layer.cornerRadius);
          ctx.fillStyle = selected ? canvasTheme.placeholder.selectedFill : canvasTheme.placeholder.fill;
          ctx.fill(path);
          ctx.strokeStyle = selected ? canvasTheme.selection : canvasTheme.placeholder.stroke;
          ctx.lineWidth = selected ? 4 : 1.5;
          ctx.stroke(path);
        }} />
    )}
    {missing && !img && <Group listening={false}><Line points={[layer.width*.35,layer.height*.58,layer.width*.47,layer.height*.44,layer.width*.55,layer.height*.51,layer.width*.65,layer.height*.42]} stroke={selected?canvasTheme.placeholder.selectedIcon:canvasTheme.placeholder.icon} strokeWidth={4} lineCap="round" lineJoin="round"/><Text x={0} y={layer.height*.64} width={layer.width} text={touch?(selected?'Choose a photo':'Tap to add photo'):selected?'Choose from Media':'Add media'} fontFamily="Inter Variable" fontStyle={selected?'bold':'normal'} fontSize={touch&&pixel?Math.min(layer.width/9,Math.max(Math.min(24,Math.max(12,layer.width/13)),12*pixel)):Math.min(24,Math.max(12,layer.width/13))} fill={selected?canvasTheme.placeholder.selectedLabel:canvasTheme.placeholder.label} align="center" listening={false}/></Group>}
    <SelectionOutline width={layer.width} height={layer.height} show={outline} touch={touch} />
  </Group>;
}
