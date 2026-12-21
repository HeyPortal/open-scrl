import { Scissors } from 'lucide-react';
import { clipRange, formatClipTime } from '@/core/document/trim';
import { useEditorSession } from '@/editor/sessionStore';
import { getMediaKind } from '@/lib/media';
import { useAssets } from '@/store/assets';
import { useEditor } from '@/store/editor';
import type { ImageLayer } from '@/types';
import { Section } from '../ui';

/** Which part of a video layer plays, with the way into the trimmer. Nothing for photos and GIFs. */
export function TrimSection({ layer }: { layer: ImageLayer }) {
  const asset = useAssets((s) => s.assets.find((item) => item.id === layer.assetId));
  if (!asset || getMediaKind(asset) !== 'video') return null;
  const clip = clipRange(layer.trim, asset.duration);
  return (
    <Section
      title="Clip"
      action={layer.trim ? <button type="button" className="insp-link text-xs font-medium text-accent hover:text-accent-hover" onClick={() => useEditor.getState().trimVideo(layer.id, null)}>Use full video</button> : undefined}
    >
      <p className="text-xs tabular-nums text-ink-dim">
        {layer.trim
          ? <>Plays <span className="text-ink">{formatClipTime(clip.start)} – {formatClipTime(clip.end)}</span> ({formatClipTime(clip.length)}{asset.duration ? ` of ${formatClipTime(asset.duration)}` : ''})</>
          : clip.length ? `Plays the full ${formatClipTime(clip.length)}` : 'Plays the full video'}
      </p>
      <button type="button" className="btn btn-secondary btn-sm w-full" onClick={() => useEditorSession.getState().setOverlay('trim')}>
        <Scissors size={13} className="shrink-0" aria-hidden /> Trim video…
      </button>
    </Section>
  );
}
