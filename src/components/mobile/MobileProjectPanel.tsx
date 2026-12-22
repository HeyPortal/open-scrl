import { useId, useState } from 'react';
import { Check, ChevronDown } from 'lucide-react';
import { useEditor } from '@/store/editor';
import { FORMATS } from '@/lib/format';
import { mobileHaptic, useHapticPreference } from '@/lib/mobileHaptics';
import { ProjectTransfer } from '../ProjectTransfer';

/** A format's proportions, drawn inside a fixed 28px box. */
function FormatGlyph({ width, height, active }: { width: number; height: number; active: boolean }) {
  const ratio = width / height;
  return (
    <span className="flex h-8 w-8 shrink-0 items-center justify-center" aria-hidden>
      <span className={`block rounded-[3px] ${active ? 'bg-accent' : 'bg-ink-faint/70'}`} style={{ width: ratio >= 1 ? 28 : Math.round(28 * ratio), height: ratio >= 1 ? Math.round(28 / ratio) : 28 }} />
    </span>
  );
}

/** Rename the project, change its slide size, and back up or restore. */
export function MobileProjectPanel({ onRestored }: { onRestored?: () => void } = {}) {
  const docName = useEditor((s) => s.doc.name);
  const setDocName = useEditor((s) => s.setDocName);
  const format = useEditor((s) => s.doc.format);
  const setFormat = useEditor((s) => s.setFormat);
  const haptics = useHapticPreference((s) => s.enabled);
  const [sizesOpen, setSizesOpen] = useState(false);
  const sizesId = useId();
  const setHaptics = useHapticPreference((s) => s.setEnabled);

  return (
    <div className="space-y-5 px-4 pb-4 pt-2">
      <label className="block">
        <span className="mb-1.5 block text-[12px] font-medium text-ink-dim">Project name</span>
        <input
          className="h-12 w-full rounded-xl border border-transparent bg-bg-inset px-3.5 font-medium text-ink placeholder:text-ink-faint focus:border-accent focus:outline-none"
          value={docName}
          onChange={(e) => setDocName(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); }}
          enterKeyHint="done"
          autoComplete="off"
          autoCapitalize="words"
          placeholder="Untitled"
        />
      </label>

      <div>
        <button
          type="button"
          aria-expanded={sizesOpen}
          aria-controls={sizesId}
          onClick={() => setSizesOpen((open) => !open)}
          className="flex min-h-14 w-full items-center gap-3 rounded-xl bg-bg-inset px-3.5 py-2 text-left transition-colors active:bg-bg-hover"
        >
          <span className="min-w-0 flex-1">
            <span className="block text-[14px] font-medium text-ink">Slide size</span>
            <span className="block truncate text-[12px] tabular-nums text-ink-dim">{format.name} · {format.width} × {format.height}</span>
          </span>
          <FormatGlyph width={format.width} height={format.height} active />
          <ChevronDown size={16} className={`shrink-0 text-ink-dim transition-transform duration-150 ${sizesOpen ? 'rotate-180' : ''}`} aria-hidden />
        </button>
        <div id={sizesId} role="radiogroup" aria-label="Canvas format" hidden={!sizesOpen} className={sizesOpen ? 'mt-2 grid grid-cols-2 gap-2' : undefined}>
          {FORMATS.map((f) => {
            const selected = f.name === format.name;
            return (
              <button
                key={f.name}
                type="button"
                role="radio"
                aria-checked={selected}
                onClick={() => setFormat(f)}
                className={`relative flex min-h-[52px] items-center gap-2 rounded-xl px-2.5 py-2 text-left ring-1 ring-inset transition-colors duration-150 ${
                  selected ? 'bg-accent-soft ring-accent' : 'bg-bg-inset ring-line-strong active:bg-bg-hover'
                }`}
              >
                <FormatGlyph width={f.width} height={f.height} active={selected} />
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-[13px] font-medium text-ink">{f.name}</span>
                  <span className="block whitespace-nowrap text-[11px] tabular-nums text-ink-faint">{f.width} × {f.height}</span>
                </span>
                {selected && <Check size={14} className="absolute bottom-2.5 right-2 text-accent" aria-hidden />}
              </button>
            );
          })}
        </div>
      </div>

      <div className="flex min-h-14 items-center justify-between gap-3 rounded-xl bg-bg-inset px-3.5 py-2.5">
        <div>
          <span id="haptics-label" className="block text-[14px] font-medium text-ink">Haptics</span>
          <p id="haptics-hint" className="text-[12px] text-ink-dim">Touch feedback on this device</p>
        </div>
        <button
          type="button"
          role="switch"
          aria-checked={haptics}
          aria-labelledby="haptics-label"
          aria-describedby="haptics-hint"
          className={`flex h-11 w-14 shrink-0 items-center rounded-full p-1.5 transition-colors ${haptics ? 'bg-accent-strong' : 'bg-bg-hover ring-1 ring-inset ring-line-strong'}`}
          onClick={() => { setHaptics(!haptics); if (!haptics) mobileHaptic('selection'); }}
        >
          <span aria-hidden className={`h-7 w-7 rounded-full bg-ink transition-transform ${haptics ? 'translate-x-4' : ''}`} />
        </button>
      </div>

      <section className="space-y-2.5 rounded-xl bg-bg-inset/60 px-3.5 py-3 ring-1 ring-inset ring-line" aria-label="Backup">
        <div>
          <span className="block text-[14px] font-medium text-ink">Backup</span>
          <p className="text-[12px] text-ink-dim">Keep an editable backup with all original photos.</p>
        </div>
        <ProjectTransfer backup onRestored={onRestored} />
      </section>
    </div>
  );
}
