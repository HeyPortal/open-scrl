import { useEffect, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent } from 'react';
import { Pause, Play, RotateCcw, X } from 'lucide-react';
import { clipRange, formatClipTime, moveClip, parseClipTime, trimFor, type ClipRange, type TrimEdge } from '@/core/document/trim';
import { findLayerSlideId } from '@/core/document/selectors';
import { editorActivity } from '@/editor/activity';
import { useEditorSession } from '@/editor/sessionStore';
import { getAssetUrl } from '@/lib/assets';
import { loopVideoClip, MAX_SLIDE_SECONDS, MIN_SLIDE_SECONDS, slideVideoDuration } from '@/lib/media';
import { drawVideoFrames } from '@/lib/videoFrames';
import { useAssets } from '@/store/assets';
import { useEditor } from '@/store/editor';
import type { AssetMeta, ImageLayer, ProjectDocumentV2 } from '@/types';
import './trim.css';

const STEP = 0.1;
const BIG_STEP = 1;
/** A press that moves less than this is a click on the clip, not a drag. */
const CLICK_SLOP = 3;
/** The out point is the first moment not shown, so its preview steps back to the last one that is. */
const LAST_FRAME = 0.04;

export function TrimDialog() {
  const [layerId] = useState(() => useEditorSession.getState().selectedLayerId);
  const doc = useEditor((s) => s.doc);
  const layer = layerId ? doc.layers[layerId] : undefined;
  const asset = useAssets((s) => layer?.kind === 'image' ? s.assets.find((a) => a.id === layer.assetId) : undefined);
  const missing = layer?.kind !== 'image' || !asset;
  useEffect(() => { if (missing) useEditorSession.getState().setOverlay(null); }, [missing]);
  return missing ? null : <Trimmer doc={doc} layer={layer} asset={asset} />;
}

function Trimmer({ doc, layer, asset }: { doc: ProjectDocumentV2; layer: ImageLayer; asset: AssetMeta }) {
  const dialogRef = useRef<HTMLDialogElement>(null);
  const videoRef = useRef<HTMLVideoElement>(null);
  const playRef = useRef<HTMLButtonElement>(null);
  const railRef = useRef<HTMLDivElement>(null);
  const playheadRef = useRef<HTMLDivElement>(null);
  const timeRef = useRef<HTMLSpanElement>(null);
  const [url, setUrl] = useState<string>();
  const [error, setError] = useState('');
  const [duration, setDuration] = useState(0);
  const [range, setRange] = useState<ClipRange>(() => clipRange(layer.trim, asset.duration));
  const [playing, setPlaying] = useState(false);
  const live = useRef(range);
  const drag = useRef<{ id: number; edge: TrimEdge; x: number; from: ClipRange; moved: boolean; resume: boolean } | null>(null);
  const pendingSeek = useRef<number | null>(null);
  const ready = duration > 0 && !error;

  useEffect(() => {
    const dialog = dialogRef.current;
    // Holding activity keeps an app update from reloading the page over an unsaved trim.
    const release = editorActivity.begin();
    if (dialog && !dialog.open) dialog.showModal();
    playRef.current?.focus();
    return release;
  }, []);

  useEffect(() => {
    let cancelled = false;
    getAssetUrl(asset.id).then((value) => {
      if (cancelled) return;
      if (value) setUrl(value); else setError('This video is missing from the project.');
    }).catch(() => { if (!cancelled) setError('This video could not be read.'); });
    return () => { cancelled = true; };
  }, [asset.id]);

  const update = (next: ClipRange) => { live.current = next; setRange(next); };
  // Seeking again before the last seek lands would stall the picture, so only the newest target waits.
  const seek = (time: number) => {
    const video = videoRef.current;
    if (!video) return;
    if (video.seeking) pendingSeek.current = time;
    else video.currentTime = time;
  };
  const play = () => void videoRef.current?.play().catch(() => undefined);
  const showEdge = (edge: TrimEdge) => seek(edge === 'end' ? Math.max(live.current.start, live.current.end - LAST_FRAME) : live.current.start);

  const onLoaded = () => {
    const video = videoRef.current;
    if (!video || duration) return;
    // Recorded WebM files can report an endless length; the importer's value is the fallback.
    const total = Number.isFinite(video.duration) && video.duration > 0 ? video.duration : asset.duration ?? 0;
    if (!total) { setError('This video doesn’t say how long it is, so it can’t be trimmed.'); return; }
    setDuration(total);
    update(clipRange(layer.trim, total));
    seek(live.current.start);
    if (!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches) play();
  };

  useEffect(() => {
    const video = videoRef.current;
    if (!video || !ready) return;
    const stopLoop = loopVideoClip(video, () => live.current);
    let frame = 0;
    const tick = () => {
      frame = requestAnimationFrame(tick);
      const { start, end } = live.current;
      const at = Math.min(end, Math.max(start, video.currentTime));
      if (playheadRef.current) playheadRef.current.style.left = `${at / duration * 100}%`;
      const text = `${formatClipTime(at - start)} / ${formatClipTime(end - start)}`;
      if (timeRef.current && timeRef.current.textContent !== text) timeRef.current.textContent = text;
    };
    tick();
    return () => { stopLoop(); cancelAnimationFrame(frame); };
  }, [ready, duration]);

  const onPointerDown = (edge: TrimEdge) => (event: PointerEvent<HTMLDivElement>) => {
    if (!ready || event.button !== 0 || drag.current) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    drag.current = { id: event.pointerId, edge, x: event.clientX, from: live.current, moved: false, resume: !videoRef.current?.paused };
  };
  const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
    const active = drag.current, rail = railRef.current;
    if (!active || active.id !== event.pointerId || !rail) return;
    const dx = event.clientX - active.x;
    if (!active.moved) {
      if (Math.abs(dx) < CLICK_SLOP) return;
      active.moved = true;
      videoRef.current?.pause();
    }
    const origin = active.edge === 'end' ? active.from.end : active.from.start;
    update(moveClip(active.from, active.edge, origin + dx / rail.clientWidth * duration, duration));
    showEdge(active.edge);
  };
  const onPointerEnd = (event: PointerEvent<HTMLDivElement>) => {
    const active = drag.current, rail = railRef.current;
    if (!active || active.id !== event.pointerId || !rail) return;
    drag.current = null;
    if (event.type === 'pointercancel') update(active.from);
    else if (!active.moved && active.edge === 'both') seek((event.clientX - rail.getBoundingClientRect().left) / rail.clientWidth * duration);
    if (active.moved && active.resume) { seek(live.current.start); play(); }
  };
  const onKeyDown = (edge: TrimEdge) => (event: KeyboardEvent<HTMLDivElement>) => {
    const step = event.shiftKey ? BIG_STEP : STEP;
    const from = edge === 'end' ? live.current.end : live.current.start;
    const to = { ArrowLeft: from - step, ArrowDown: from - step, ArrowRight: from + step, ArrowUp: from + step, PageDown: from - BIG_STEP, PageUp: from + BIG_STEP, Home: 0, End: duration }[event.key];
    if (to === undefined || !ready) return;
    event.preventDefault();
    set(edge, to);
  };
  const set = (edge: TrimEdge, to: number) => {
    videoRef.current?.pause();
    update(moveClip(live.current, edge, to, duration));
    showEdge(edge);
  };

  const trim = ready ? trimFor(range, duration) : layer.trim ?? null;
  const slideSeconds = useMemo(() => {
    const slideId = findLayerSlideId(doc, layer.id);
    if (!slideId || !ready) return 0;
    const assets = new Map(useAssets.getState().assets.map((item) => [item.id, item.id === asset.id ? { ...item, duration } : item]));
    const draft = { ...doc, layers: { ...doc.layers, [layer.id]: { ...layer, trim } } };
    return slideVideoDuration(draft, slideId, (id) => assets.get(id));
    // `trim` is rebuilt on every render; its ends are what matter.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [doc, layer, asset.id, duration, ready, trim?.start, trim?.end]);

  const close = () => dialogRef.current?.close();
  const done = () => { useEditor.getState().trimVideo(layer.id, trim); close(); };
  const percent = (seconds: number) => `${ready ? seconds / duration * 100 : 0}%`;
  const handle = (edge: TrimEdge, label: string, now: number, min: number, max: number) => ({
    role: 'slider', tabIndex: ready ? 0 : -1, 'aria-label': label, 'aria-disabled': !ready || undefined,
    'aria-valuemin': round(min), 'aria-valuemax': round(max), 'aria-valuenow': round(now), 'aria-valuetext': formatClipTime(now),
    onPointerDown: onPointerDown(edge), onPointerMove, onPointerUp: onPointerEnd, onPointerCancel: onPointerEnd, onKeyDown: onKeyDown(edge),
  } as const);

  return (
    <dialog ref={dialogRef} className="studio-dialog trim-dialog" aria-labelledby="trim-title" onClose={() => useEditorSession.getState().setOverlay(null)}>
      <div className="studio-dialog-head">
        <div className="min-w-0">
          <h1 id="trim-title" className="heading-md">Trim video</h1>
          <p className="mt-0.5 truncate text-xs text-ink-dim">{asset.name}</p>
        </div>
        <button type="button" className="icon-btn" aria-label="Close without trimming" title="Close" onClick={close}><X size={17} aria-hidden /></button>
      </div>

      <div className="trim-body">
        <div className="trim-stage" style={{ '--ratio': asset.width / asset.height } as CSSProperties}>
          {url && (
            <video
              ref={videoRef} src={url} muted playsInline preload="auto" aria-label="Clip preview"
              onLoadedData={onLoaded}
              onError={() => setError('This browser can’t play this video.')}
              onPlay={() => setPlaying(true)} onPause={() => setPlaying(false)}
              onSeeked={() => { const next = pendingSeek.current; pendingSeek.current = null; if (next !== null) seek(next); }}
              onClick={() => (videoRef.current?.paused ? play() : videoRef.current?.pause())}
            />
          )}
        </div>
        {error && <p role="alert" className="text-center text-xs text-danger">{error}</p>}

        <div className="trim-controls">
          <button ref={playRef} type="button" className="trim-play" aria-label={playing ? 'Pause' : 'Play clip'} aria-disabled={!ready} onClick={() => { if (ready) { if (playing) videoRef.current?.pause(); else play(); } }}>
            {playing ? <Pause size={18} fill="currentColor" aria-hidden /> : <Play size={18} fill="currentColor" aria-hidden />}
          </button>
          <div className="trim-track">
            <div ref={railRef} className="trim-rail">
              <Filmstrip url={ready ? url : undefined} />
              <div className="trim-shade" style={{ left: 0, width: percent(range.start) }} />
              <div className="trim-shade" style={{ right: 0, left: percent(range.end) }} />
              <div className="trim-clip" style={{ left: percent(range.start), width: percent(range.length) }}>
                <div className="trim-move" {...handle('both', 'Clip position', range.start, 0, Math.max(0, duration - range.length))} />
                <div className="trim-handle trim-handle-start" {...handle('start', 'Clip start', range.start, 0, range.end)} />
                <div className="trim-handle trim-handle-end" {...handle('end', 'Clip end', range.end, range.start, duration)} />
              </div>
              <div ref={playheadRef} className="trim-playhead" hidden={!ready} />
            </div>
          </div>
        </div>

        <div className="trim-times">
          <TimeField label="Start" value={range.start} disabled={!ready} onCommit={(value) => set('start', value)} />
          <TimeField label="End" value={range.end} disabled={!ready} onCommit={(value) => set('end', value)} />
          <TimeField label="Length" value={range.length} disabled={!ready} onCommit={(value) => set('end', live.current.start + value)} />
          <span ref={timeRef} className="trim-elapsed" aria-hidden />
        </div>
        <p className="trim-hint" role="status">{ready ? exportHint(range.length, slideSeconds) : ''}</p>
      </div>

      <div className="trim-foot">
        <button type="button" className="btn btn-ghost" disabled={!ready || !trim} onClick={() => { update(clipRange(null, duration)); seek(0); }}><RotateCcw size={14} aria-hidden /> Use full video</button>
        <span className="flex-1" />
        <button type="button" className="btn btn-secondary trim-cancel" onClick={close}>Cancel</button>
        <button type="button" className="btn btn-primary" disabled={!ready} onClick={done}>Done</button>
      </div>
    </dialog>
  );
}

const round = (seconds: number) => Math.round(seconds * 100) / 100;

function exportHint(length: number, slide: number) {
  const exports = `The slide exports as a ${Number(slide.toFixed(1))}-second video`;
  if (length > MAX_SLIDE_SECONDS) return `Slides export up to ${MAX_SLIDE_SECONDS} seconds, so the end of this clip will be cut off.`;
  if (slide - length < 0.05) return `${exports}. The original file isn’t changed.`;
  return slide <= MIN_SLIDE_SECONDS ? `${exports}, the shortest allowed, so this clip repeats to fill it.` : `${exports} because another clip on it is longer. This one repeats to fill it.`;
}

/** Evenly spaced frames of the whole video, drawn as they decode. */
function Filmstrip({ url }: { url?: string }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current, ctx = canvas?.getContext('2d');
    if (!url || !canvas || !ctx) return;
    const controller = new AbortController();
    const ratio = Math.min(2, window.devicePixelRatio || 1);
    const height = canvas.height = Math.round(canvas.clientHeight * ratio);
    const width = canvas.width = Math.round(canvas.clientWidth * ratio);
    let count = 1;
    void drawVideoFrames(url, (duration) => {
      count = Math.min(16, Math.max(5, Math.round(width / height)));
      return Array.from({ length: count }, (_, index) => (index + 0.5) / count * (Number.isFinite(duration) ? duration : 1));
    }, (video, index) => {
      const x = Math.floor(index * width / count), cell = Math.ceil(width / count);
      const scale = Math.max(cell / video.videoWidth, height / video.videoHeight);
      const sw = cell / scale, sh = height / scale;
      ctx.drawImage(video, (video.videoWidth - sw) / 2, (video.videoHeight - sh) / 2, sw, sh, x, 0, cell, height);
    }, controller.signal).catch(() => undefined);
    return () => controller.abort();
  }, [url]);
  return <canvas ref={ref} className="trim-film" aria-hidden />;
}

function TimeField({ label, value, disabled, onCommit }: { label: string; value: number; disabled: boolean; onCommit: (seconds: number) => void }) {
  const [draft, setDraft] = useState<string | null>(null);
  const commit = () => {
    const seconds = draft === null ? null : parseClipTime(draft);
    setDraft(null);
    if (seconds !== null && formatClipTime(seconds) !== formatClipTime(value)) onCommit(seconds);
  };
  return (
    <label className="trim-field">
      <span>{label}</span>
      <input
        className="input" inputMode="text" autoComplete="off" spellCheck={false} disabled={disabled}
        value={draft ?? formatClipTime(value)}
        onFocus={(event) => event.target.select()}
        onChange={(event) => setDraft(event.target.value)}
        onBlur={commit}
        onKeyDown={(event) => {
          if (event.key === 'Enter') { event.preventDefault(); commit(); }
          else if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
            event.preventDefault();
            setDraft(null);
            onCommit(value + (event.key === 'ArrowUp' ? 1 : -1) * (event.shiftKey ? BIG_STEP : STEP));
          }
        }}
      />
    </label>
  );
}
