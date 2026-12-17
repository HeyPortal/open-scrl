import type { ReactNode } from 'react';
import { useEditorSession } from '@/editor/sessionStore';
import { ContextMenuHost } from '@/components/Menu';
import { EditorOverlays } from '@/components/Overlays';
import { PhonePreview } from '@/components/preview/PhonePreview';
import { useEditorView } from '@/editor/viewStore';

/** Mount once inside a shell, alongside its visual layout. */
export function EditorShellServices({ mobileExport }: { mobileExport?: ReactNode } = {}) {
  const exporting = useEditorSession((s) => s.overlay === 'export');
  const previewOpen = useEditorView((s) => s.previewOpen);
  return <><ContextMenuHost />{exporting && mobileExport ? mobileExport : <EditorOverlays />}{previewOpen && <PhonePreview />}</>;
}
