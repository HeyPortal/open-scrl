import { useMemo } from 'react';
import { useEditor } from '@/store/editor';
import { slideScene } from '@/render/preview';

export type PreviewMode = 'feed' | 'grid';

/** Instagram's profile grid shows each post's cover at 3:4. */
export const GRID_RATIO = 3 / 4;

export const handleFor = (name: string) =>
  name.trim().toLowerCase().replace(/[^a-z0-9._]+/g, '.').replace(/^\.+|\.+$/g, '') || 'your.account';

/** Feed posts display between 1.91:1 and 3:4; taller formats are cropped to 3:4. */
export const feedAspectRatio = (format: { width: number; height: number }) =>
  Math.max(0.75, Math.min(1.91, format.width / format.height));

export const isStoryFormat = (format: { width: number; height: number }) =>
  format.width / format.height < 0.7;

export function useSlides() {
  const doc = useEditor((s) => s.doc);
  return useMemo(() => doc.slideOrder.map((id) => ({ id, scene: slideScene(doc, id) })), [doc]);
}
