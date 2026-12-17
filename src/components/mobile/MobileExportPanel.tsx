import { useEffect, useId, useRef, type CSSProperties } from 'react';
import { Check, ChevronDown, Download, Loader2, Package, Share2, Smartphone, X } from 'lucide-react';
import { useEditorView } from '@/editor/viewStore';
import { ExportPanorama } from '../export/ExportPanorama';
import { useExportPlan, type ExportScope } from '../export/useExportPlan';
import './export/mobileExport.css';

/** Full-screen, touch-first phone Export page. */
export function MobileExportPanel({ onDone }: { onDone: () => void }) {
  const id = useId();
  const previewOpen = useEditorView((s) => s.previewOpen);
  const previewButton = useRef<HTMLButtonElement>(null);
  const pageRef = useRef<HTMLDivElement>(null);
  const onDoneRef = useRef(onDone);
  onDoneRef.current = onDone;

  const {
    doc, state, settings, scope, setScope, toggle, selectAll, clearChosen,
    fileName, setFileName, animatedCount, checking, inspectionError, retryInspection,
    capabilities, indexes, included, error, shareFiles, busyElsewhere, canShare, share, submit, resetOutcome,
    isHdr, hdrUnavailable, single, stillCount, safe, downloadName, action, imagesLocked,
    hdrSummary, mobileHdrNote, compactSummary,
  } = useExportPlan();

  useEffect(() => {
    const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    // Move focus into the modal page so screen readers and keyboards start inside it.
    pageRef.current?.focus({ preventScroll: true });
    const onKey = (event: KeyboardEvent) => {
      if (useEditorView.getState().previewOpen) return;
      const page = pageRef.current;
      if (event.key === 'Tab' && page) {
        const controls = [...page.querySelectorAll<HTMLElement>('button, input, select, summary, [tabindex]')]
          .filter((el) => el.tabIndex >= 0 && !el.matches(':disabled, [hidden], input[type=hidden], input[type=radio]:not(:checked)')
            && (el.tagName === 'SUMMARY' || !el.closest('details:not([open])')));
        const edge = event.shiftKey ? controls[0] : controls.at(-1);
        if (!page.contains(document.activeElement) || document.activeElement === page || document.activeElement === edge) {
          event.preventDefault();
          (event.shiftKey ? controls.at(-1) : controls[0])?.focus();
        }
      }
      if (event.key === 'Escape') {
        event.preventDefault();
        event.stopPropagation();
        onDoneRef.current();
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      if (opener?.isConnected) opener.focus();
    };
  }, []);

  const wasPreviewOpen = useRef(false);
  useEffect(() => {
    if (wasPreviewOpen.current && !previewOpen) previewButton.current?.focus({ preventScroll: true });
    wasPreviewOpen.current = previewOpen;
  }, [previewOpen]);

  const slideCountLabel = indexes.length === doc.slideOrder.length
    ? `${doc.slideOrder.length} ${doc.slideOrder.length === 1 ? 'slide' : 'slides'}`
    : `${indexes.length} of ${doc.slideOrder.length} slides`;

  const changeScope = (next: ExportScope) => { resetOutcome(); setScope(next); };
  const updateSettings = (next: Parameters<typeof state.setSettings>[0]) => { resetOutcome(); state.setSettings(next); };
  const isDone = !state.exporting && state.outcome === 'complete' && !error;

  return (
    <div inert={previewOpen} aria-hidden={previewOpen || undefined} ref={pageRef} tabIndex={-1} role="dialog" aria-modal="true" aria-label="Export" className="mexp-page">
      <form className="mexp-form" onSubmit={(event) => void submit(event)}>
        <header className="mexp-header">
          <button type="button" className="mexp-close" aria-label="Close Export" onClick={onDone}>
            <span className="mexp-close-chip" aria-hidden><X size={18} /></span>
          </button>
          <div className="mexp-heading">
            <h2 className="mexp-title">Export</h2>
            <p className="mexp-subtitle">
              <span className="mexp-subtitle-name">{doc.name || 'Untitled'}</span>
              <span aria-hidden>·</span>
              <span>{slideCountLabel}</span>
              <span aria-hidden>·</span>
              <span>{doc.format.name}</span>
            </p>
          </div>
          <button
            type="button"
            className="mexp-preview-btn"
            aria-label="Preview on phone"
            ref={previewButton}
            onClick={() => useEditorView.getState().setPreviewOpen(true)}
          >
            <span className="mexp-preview-pill">
              <Smartphone size={14} aria-hidden />
              Preview
            </span>
          </button>
        </header>

        <div className="mexp-body scrollbar-thin">
          <div className="mexp-hero-col">
            <section className="mexp-stage" aria-label="Preview" style={{ '--mexp-slides': doc.slideOrder.length, '--mexp-slide-aspect': doc.format.width / doc.format.height } as CSSProperties}>
              <ExportPanorama
                doc={doc}
                included={included}
                choosing={scope === 'chosen' && !state.exporting}
                checkerboard={settings.format === 'png'}
                onToggle={(slideId, on) => { resetOutcome(); toggle(slideId, on); }}
                maxHeight="fit"
              />
            </section>

            <div className="mexp-scope-wrap">
              <div className="mexp-segments" role="radiogroup" aria-label="Slides">
                {([
                  ['all', 'All', 'All slides'],
                  ['current', 'This slide', 'This slide'],
                  ['chosen', 'Choose', 'Choose slides'],
                ] as const).map(([value, label, ariaLabel]) => (
                  <label key={value}>
                    <input
                      type="radio"
                      name={`${id}-scope`}
                      value={value}
                      aria-label={ariaLabel}
                      checked={scope === value}
                      disabled={state.exporting}
                      onChange={() => changeScope(value)}
                    />
                    <span>{label}</span>
                  </label>
                ))}
              </div>

              {scope === 'chosen' && (
                <div className="mexp-pick-actions">
                  <span>{indexes.length ? `${indexes.length} selected` : 'Tap slides above'}</span>
                  <button type="button" disabled={state.exporting} onClick={() => { resetOutcome(); selectAll(); }}>Select all</button>
                  <button type="button" disabled={state.exporting} onClick={() => { resetOutcome(); clearChosen(); }}>Clear</button>
                </div>
              )}
            </div>
          </div>

          <div className="mexp-controls-col scrollbar-thin">
            <fieldset disabled={state.exporting} className="mexp-settings">
              <div className="mexp-field">
                <div className="mexp-format-grid" role="radiogroup" aria-label="Image format">
                  {([
                    ['png', 'PNG', 'Best quality', false],
                    ['jpeg', 'JPEG', 'Smaller files', false],
                    ['hdr', 'HDR', 'Bright highlights', !capabilities?.hdr],
                  ] as const).map(([value, title, sub, optionDisabled]) => (
                    <label key={value} className="mexp-format-tile">
                      <input
                        type="radio"
                        name={`${id}-format`}
                        value={value}
                        aria-label={title}
                        aria-describedby={`${id}-fmt-${value}`}
                        checked={settings.format === value}
                        disabled={imagesLocked || optionDisabled}
                        onChange={() => updateSettings({ format: value })}
                      />
                      <span className="mexp-format-card">
                        <span className="mexp-format-name">{title}</span>
                        <span id={`${id}-fmt-${value}`} className="mexp-format-sub">{sub}</span>
                      </span>
                    </label>
                  ))}
                </div>
                {mobileHdrNote && <p className="mexp-hdr-note">{mobileHdrNote}</p>}
              </div>

              <div className="mexp-row">
                <span className="mexp-row-label">Size</span>
                <div className="mexp-size-seg" role="radiogroup" aria-label="Image resolution">
                  {([1, 2] as const).map((ratio) => {
                    const w = doc.format.width * ratio;
                    const h = doc.format.height * ratio;
                    return (
                      <label key={ratio}>
                        <input
                          type="radio"
                          name={`${id}-scale`}
                          value={String(ratio)}
                          aria-label={`${ratio}×`}
                          aria-describedby={`${id}-size-${ratio}`}
                          checked={settings.pixelRatio === ratio}
                          disabled={imagesLocked}
                          onChange={() => updateSettings({ pixelRatio: ratio })}
                        />
                        <span className="mexp-size-opt">
                          <span className="mexp-size-scale">{ratio}×</span>
                          <span id={`${id}-size-${ratio}`} className="mexp-size-dims">{w} × {h}</span>
                        </span>
                      </label>
                    );
                  })}
                </div>
              </div>

              {settings.format === 'jpeg' && stillCount > 0 && (
                <div className="mexp-row mexp-row-quality">
                  <span className="mexp-row-label">Quality</span>
                  <div className="mexp-quality">
                    <input
                      type="range"
                      className="range"
                      aria-label="JPEG quality"
                      min="50"
                      max="100"
                      step="1"
                      value={Math.round(settings.quality * 100)}
                      style={{ '--fill': `${(Math.round(settings.quality * 100) - 50) * 2}%` } as CSSProperties}
                      onChange={(event) => updateSettings({ quality: Number(event.target.value) / 100 })}
                    />
                    <output>{Math.round(settings.quality * 100)}%</output>
                  </div>
                </div>
              )}

              {animatedCount > 0 && !(isHdr && single) && (
                <div className="mexp-row">
                  <span className="mexp-row-label">Animations</span>
                  <div className="mexp-segments mexp-segments-compact" role="radiogroup" aria-label="Animated slides">
                    {([['auto', 'MP4'], ['still', 'Still']] as const).map(([value, label]) => (
                      <label key={value}>
                        <input
                          type="radio"
                          name={`${id}-animation`}
                          value={value}
                          checked={(settings.animation ?? 'auto') === value}
                          onChange={() => updateSettings({ animation: value })}
                        />
                        <span>{label}</span>
                      </label>
                    ))}
                  </div>
                </div>
              )}

              <details
                className="mexp-more"
                onToggle={(event) => {
                  if (event.currentTarget.open && typeof event.currentTarget.scrollIntoView === 'function') {
                    event.currentTarget.scrollIntoView({ block: 'nearest' });
                  }
                }}
              >
                <summary className="mexp-more-summary">
                  <span>More options</span>
                  <span className="mexp-more-hint">{downloadName}</span>
                  <ChevronDown size={16} className="mexp-more-chevron" aria-hidden />
                </summary>
                <div className="mexp-more-body">
                  <label className="mexp-filename-label" htmlFor={`${id}-filename`}>File name</label>
                  <div className="mexp-filename-field">
                    <input
                      id={`${id}-filename`}
                      aria-label="Export file name"
                      value={fileName}
                      maxLength={120}
                      placeholder="project"
                      spellCheck={false}
                      onChange={(event) => { resetOutcome(); setFileName(event.target.value); }}
                    />
                    <span aria-hidden>{downloadName.slice(safe.length)}</span>
                  </div>
                </div>
              </details>
            </fieldset>
          </div>
        </div>

        <footer className="mexp-footer">
          {state.exporting ? (
            <>
              <div className="mexp-progress">
                <span role="status">{state.progress}</span>
                <div role="progressbar" aria-label="Export progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={state.fraction === null ? undefined : Math.round(state.fraction * 100)}>
                  <span style={state.fraction === null ? undefined : { width: `${Math.max(2, state.fraction * 100)}%` }} data-indeterminate={state.fraction === null} />
                </div>
              </div>
              <button className="mexp-cancel" type="button" disabled={state.cancelling} onClick={state.cancel}>
                {state.cancelling ? 'Cancelling…' : 'Cancel export'}
              </button>
            </>
          ) : isDone ? (
            <div className="mexp-done">
              <div className="mexp-done-status" role="status">
                <span className="mexp-done-icon" aria-hidden><Check size={16} strokeWidth={2.5} /></span>
                <div className="mexp-done-copy">
                  <span>Your download is ready.</span>
                  {hdrSummary && <small className="mexp-hdr-summary">{hdrSummary}</small>}
                </div>
              </div>
              <div className="mexp-done-actions">
                {canShare && (
                  <button type="button" className="mexp-submit" onClick={() => void share()}>
                    <Share2 size={17} aria-hidden />
                    {shareFiles.length === 1 ? 'Share image' : 'Share images'}
                  </button>
                )}
                <button type="button" className="mexp-done-close" data-solo={!canShare || undefined} onClick={onDone}>
                  Done
                </button>
              </div>
            </div>
          ) : (
            <>
              {error && (
                <div className="mexp-feedback" data-tone="error">
                  <p role="alert">{error}</p>
                  {inspectionError && <button type="button" onClick={retryInspection}>Retry check</button>}
                </div>
              )}
              {!state.exporting && state.outcome === 'cancelled' && !error && (
                <p className="mexp-feedback" role="status">Export cancelled. You can change the settings and try again.</p>
              )}
              <p className="mexp-summary" aria-live="polite">{compactSummary}</p>
              <button
                className="mexp-submit"
                type="submit"
                disabled={busyElsewhere || checking || indexes.length === 0 || Boolean(inspectionError) || hdrUnavailable}
              >
                {checking ? <Loader2 size={17} className="animate-spin" aria-hidden /> : single ? <Download size={17} aria-hidden /> : <Package size={17} aria-hidden />}
                {busyElsewhere ? 'Another project is exporting…' : action}
              </button>
            </>
          )}
        </footer>
      </form>
    </div>
  );
}
