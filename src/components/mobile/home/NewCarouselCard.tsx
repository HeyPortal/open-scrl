import { forwardRef } from 'react';
import { ArrowRight, Check, Loader2 } from 'lucide-react';
import type { Format } from '@/types';
import { FORMATS } from '@/lib/format';
import { fitBox } from '../../home/projectDisplay';

/** Tiles are narrow, so drop the network prefix on screen. The stored name still goes to assistive tech and the document. */
const SHORT_NAMES: Record<string, string> = { 'IG Portrait': 'Portrait', 'IG Square': 'Square', 'IG Story / Reels': 'Story / Reel', 'IG Landscape': 'Landscape', 'IG Portrait 3:4': 'Portrait 3:4', 'IG Landscape 4:3': 'Landscape 4:3', 'IG Landscape 3:2': 'Landscape 3:2', 'IG Landscape 16:9': 'Landscape 16:9' };

interface NewCarouselCardProps {
  /** Returning visitors get the name and a short Create button on one row; the first visit gets the full-width button. */
  compact: boolean;
  format: Format;
  onFormatChange: (format: Format) => void;
  name: string;
  onNameChange: (name: string) => void;
  creating: boolean;
  /** Another create/open is in flight; disables the controls. */
  busy: boolean;
  onSubmit: () => void;
}

function FormatChip({ format, selected, onSelect }: { format: Format; selected: boolean; onSelect: () => void }) {
  const box = fitBox(format, 34, 42);
  return (
    <button type="button" role="radio" aria-checked={selected} aria-label={`${format.name}, ${format.width} × ${format.height}`} onClick={onSelect} className="home-format">
      <span className="home-format-well">
        <span className="home-format-frame" style={box} aria-hidden />
        <span className="home-format-check" aria-hidden><Check size={11} strokeWidth={3} /></span>
      </span>
      <span className="home-format-name">{SHORT_NAMES[format.name] ?? format.name}</span>
      <span className="home-format-size">{format.width}×{format.height}</span>
    </button>
  );
}

export const NewCarouselCard = forwardRef<HTMLFormElement, NewCarouselCardProps>(function NewCarouselCard(
  { compact, format, onFormatChange, name, onNameChange, creating, busy, onSubmit },
  ref,
) {
  return (
    <form
      ref={ref}
      aria-labelledby="home-new-title"
      className="home-create"
      onSubmit={(event) => {
        event.preventDefault();
        if (!busy) onSubmit();
      }}
    >
      <h2 id="home-new-title" className="home-section-title">New carousel</h2>

      <div role="radiogroup" aria-label="Canvas format" className="home-formats home-hscroll">
        {FORMATS.map((option) => (
          <FormatChip key={option.name} format={option} selected={option.name === format.name} onSelect={() => onFormatChange(option)} />
        ))}
      </div>

      <div className={compact ? 'home-create-row' : undefined}>
        <label className="home-name">
          <input
            value={name}
            onChange={(event) => onNameChange(event.target.value)}
            placeholder="Untitled"
            autoComplete="off"
            autoCapitalize="sentences"
            enterKeyHint="go"
            maxLength={120}
            aria-label="Project name"
          />
        </label>

        <button type="submit" disabled={busy} aria-busy={creating} aria-label={compact && !creating ? 'Create carousel' : undefined} className="home-button home-button-lg home-create-button">
          {creating ? <Loader2 size={18} className="animate-spin" aria-hidden /> : null}
          {creating ? 'Creating…' : compact ? 'Create' : 'Create carousel'}
          {!creating && !compact && <ArrowRight size={17} strokeWidth={2.25} aria-hidden />}
        </button>
      </div>
    </form>
  );
});
