import { useEditor } from '@/store/editor';
import { Plus } from 'lucide-react';
import { useEditorSession } from '@/editor/sessionStore';
import { PanelHeader } from '../ui';

const PRESETS = [
  { name: 'Big headline', text: 'BIG IDEA', size: 200, weight: 800 },
  { name: 'Headline', text: 'Your headline', size: 120, weight: 700 },
  { name: 'Subheading', text: 'A subheading', size: 64, weight: 500 },
  { name: 'Body', text: 'Body text\non multiple lines', size: 36, weight: 400 },
  { name: 'Caption', text: 'caption · 2026', size: 24, weight: 400 },
];

/** `sheet` is the touch layout used inside the mobile bottom sheet; `sidebar` is the desktop panel. */
export function TextPanel({ layout = 'sidebar', onAdded }: { layout?: 'sidebar' | 'sheet'; /** Called once a text box is on the slide and open for typing (sheet only). */ onAdded?: () => void }) {
  const sheet = layout === 'sheet';
  const addText = useEditor((s) => s.addTextLayer);
  const updateLayer = useEditor((s) => s.updateLayer);
  const selectedLayerId = useEditorSession((s) => s.selectedLayerId);
  const selectedLayer = useEditor((s) => selectedLayerId ? s.doc.layers[selectedLayerId] : undefined);

  /** On a phone a new box opens for typing at once; the request has to come from the tap for the keyboard to open. */
  const startTyping = (id: string) => {
    if (!sheet) return;
    useEditorSession.getState().requestTextEdit(id, useEditor.getState().doc.id);
    onAdded?.();
  };

  const apply = (preset: (typeof PRESETS)[number]) => {
    const style = { fontSize: preset.size, fontWeight: preset.weight };
    if (selectedLayerId && selectedLayer?.kind === 'text') {
      // Only the look: the words are the user's.
      updateLayer(selectedLayerId, style);
      return;
    }
    const editor = useEditor.getState();
    if (editor.transaction || editor.readOnlyError) return;
    const tx = editor.beginTransaction('Add text');
    let id: string;
    try {
      id = addText(preset.text);
      updateLayer(id, style);
      editor.commitTransaction(tx);
    } catch (error) {
      editor.cancelTransaction(tx);
      throw error;
    }
    startTyping(id);
  };

  const insert = () => {
    if (useEditor.getState().readOnlyError) return;
    startTyping(addText(sheet ? 'Double-tap to edit' : undefined));
  };

  const editing = selectedLayerId && selectedLayer?.kind === 'text';

  return (
    <div className={sheet ? 'lib-panel flex flex-col' : 'lib-panel flex h-full flex-col'}>
      {!sheet && <PanelHeader title="Text" />}
      <div className={sheet ? 'px-4 pb-4 pt-1' : 'px-3 pb-3'}>
        <button className={sheet ? 'btn btn-primary h-12 w-full gap-2 !rounded-xl text-[15px]' : 'btn btn-primary w-full'} onClick={insert}>
          <Plus size={sheet ? 18 : 16} aria-hidden /> Add text box
        </button>
      </div>
      <div className={`flex items-center justify-between border-t border-line pb-2 pt-3 ${sheet ? 'px-4' : 'px-3'}`}>
        <h3 className="section-title">Styles</h3>
        <span className={`text-[11px] ${editing ? 'font-medium text-accent' : 'text-ink-dim'}`}>{editing ? 'Applies to selected text' : sheet ? 'Tap to add' : 'Click to add'}</span>
      </div>
      <div className={sheet ? 'flex flex-col gap-2 px-4 pb-4' : 'flex min-h-0 flex-1 flex-col gap-2 overflow-auto px-3 pb-4 scrollbar-thin'}>
        {PRESETS.map((p) => (
          <button key={p.name} onClick={() => apply(p)} className={`lib-tile relative rounded-lg bg-bg-inset text-left ${sheet ? 'min-h-[64px] px-4 py-3.5 active:bg-bg-hover' : 'px-3.5 py-3'}`}>
            <div className="truncate pr-7 leading-tight text-ink" style={{ fontSize: Math.max(13, Math.min(p.size / 5, 30)), fontWeight: p.weight }}>
              {p.text.split('\n')[0]}
            </div>
            <div className="mt-1 text-[11px] text-ink-dim">{p.name} · {p.size}px</div>
            <span className="lib-tile-add absolute right-2.5 top-1/2 flex h-6 w-6 -translate-y-1/2 items-center justify-center rounded-full bg-accent-soft text-accent" aria-hidden><Plus size={14} /></span>
          </button>
        ))}
      </div>
      {!sheet && <p className="mt-auto shrink-0 border-t border-line px-3 py-3 text-[11px] leading-relaxed text-ink-dim">Tip: double-click text on the canvas to edit it in place.</p>}
    </div>
  );
}
