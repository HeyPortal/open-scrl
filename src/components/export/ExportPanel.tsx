import { useId, type CSSProperties, type ReactNode } from 'react';
import { Check, Download, FileImage, Loader2, Package, Share2, Smartphone } from 'lucide-react';
import { useEditorView } from '@/editor/viewStore';
import { ProjectTransfer } from '../ProjectTransfer';
import { ExportPanorama } from './ExportPanorama';
import { useExportPlan } from './useExportPlan';
import './export.css';

/** Export controls for the desktop export dialog. */
export function ExportPanel({ onDone }: { onDone: () => void }) {
  const id = useId();
  const {
    doc, state, settings, scope, setScope, toggle, selectAll, clearChosen,
    fileName, setFileName, animatedCount, checking, inspectionError, retryInspection,
    capabilities, indexes, included, error, busyElsewhere, canShare, share, submit,
    isHdr, hdrUnavailable, single, stillCount, videoCount, width, height, safe,
    downloadName, action, imagesLocked, kind, hdrSummary, hdrNote,
  } = useExportPlan();

  return <form className="export-panel" onSubmit={(event) => void submit(event)}>
    <div className="export-fields scrollbar-thin">
      <section className="export-stage" aria-label="Preview">
        <ExportPanorama doc={doc} included={included} choosing={scope === 'chosen' && !state.exporting} checkerboard={settings.format === 'png'} onToggle={toggle} />
        <div className="export-stage-caption">
          <p className="export-project">{doc.name || 'Untitled'}</p>
          <span>{indexes.length === doc.slideOrder.length ? `${doc.slideOrder.length} ${doc.slideOrder.length === 1 ? 'slide' : 'slides'}` : `${indexes.length} of ${doc.slideOrder.length} slides`} · {doc.format.name}</span>
        </div>
      </section>
      <fieldset disabled={state.exporting} className="export-settings">
        <div className="export-scope">
          <Segments label="Slides" name={`${id}-scope`} value={scope} onChange={setScope} options={[['all', 'All slides'], ['current', 'This slide'], ['chosen', 'Choose slides']]} />
          {scope === 'chosen' && <div className="export-pick-actions"><span>{indexes.length ? `${indexes.length} selected` : 'Tap slides above to include them'}</span><button type="button" onClick={selectAll}>Select all</button><button type="button" onClick={clearChosen}>Clear</button></div>}
        </div>
        <div className="export-group">
          <Row label="Format" hint={isHdr ? 'Adaptive HDR JPEG with gain map' : settings.format === 'jpeg' ? 'Smaller files, no transparency' : 'Lossless, keeps transparency'}>
            <Segments label="Image format" name={`${id}-format`} value={settings.format} disabled={imagesLocked} onChange={(format) => state.setSettings({ format })} options={[['png', 'PNG'], ['jpeg', 'JPEG'], ['hdr', 'HDR', !capabilities?.hdr]]} compact="3" />
          </Row>
          <p className="export-hdr-note">{hdrNote}</p>
          <Row label="Size" hint={settings.pixelRatio === 2 ? 'Double size for extra detail' : 'Native size for every platform'}>
            <Segments label="Image resolution" name={`${id}-scale`} value={String(settings.pixelRatio) as '1' | '2'} disabled={imagesLocked} onChange={(value) => state.setSettings({ pixelRatio: Number(value) })} options={[['1', '1×'], ['2', '2×']]} compact />
          </Row>
          {settings.format === 'jpeg' && stillCount > 0 && <Row label="Quality" hint={settings.quality >= .9 ? 'Best quality' : settings.quality >= .75 ? 'Balanced' : 'Smallest file'}>
            <div className="export-quality"><input type="range" className="range" aria-label="JPEG quality" min="50" max="100" step="1" value={Math.round(settings.quality * 100)} style={{ '--fill': `${(Math.round(settings.quality * 100) - 50) * 2}%` } as CSSProperties} onChange={(event) => state.setSettings({ quality: Number(event.target.value) / 100 })} /><output>{Math.round(settings.quality * 100)}%</output></div>
          </Row>}
          {animatedCount > 0 && !(isHdr && single) && <Row label="Animations" hint={settings.animation === 'still' ? 'First frame as an image' : 'H.264 video, Instagram ready'}>
            <Segments label="Animated slides" name={`${id}-animation`} value={settings.animation ?? 'auto'} onChange={(animation: 'auto' | 'still') => state.setSettings({ animation })} options={[['auto', 'MP4'], ['still', 'Still']]} compact />
          </Row>}
          <Row label="File name" htmlFor={`${id}-filename`}>
            <div className="export-filename-field"><input id={`${id}-filename`} aria-label="Export file name" value={fileName} maxLength={120} placeholder="project" spellCheck={false} onChange={(event) => setFileName(event.target.value)} /><span aria-hidden>{downloadName.slice(safe.length)}</span></div>
          </Row>
        </div>
      </fieldset>
      <div className="export-output" aria-live="polite">
        <span className="export-output-icon" aria-hidden>{single ? <FileImage size={18} /> : <Package size={18} />}</span>
        <div>
          <p>{checking ? 'Checking slides…' : indexes.length === 0 ? 'Choose at least one slide.' : single ? 'One file' : `${indexes.length} numbered ${indexes.length === 1 ? 'file' : 'files'} in a ZIP`}</p>
          {!checking && stillCount > 0 && <span>{kind} · {width} × {height} px{settings.format === 'jpeg' ? ' · White behind transparency' : ''}</span>}
          {!checking && videoCount > 0 && <span>{videoCount} MP4 {videoCount === 1 ? 'video' : 'videos'} · {doc.format.width} × {doc.format.height} px</span>}
          {indexes.length > 0 && <span className="export-filename" title={downloadName}>{downloadName}</span>}
        </div>
      </div>
      {error && <div className="export-feedback" data-tone="error"><p role="alert">{error}</p>{inspectionError && <button type="button" onClick={retryInspection}>Retry check</button>}</div>}
      {!state.exporting && state.outcome === 'complete' && !error && <div className="export-feedback" role="status"><Check size={15} aria-hidden /><span>Your download is ready.{hdrSummary && <small className="export-hdr-summary">{hdrSummary}</small>}</span>{canShare && <button type="button" className="export-share" onClick={() => void share()}><Share2 size={14} aria-hidden />Share images</button>}</div>}
      {!state.exporting && state.outcome === 'cancelled' && <p className="export-feedback" role="status">Export cancelled. You can change the settings and try again.</p>}
      <section className="export-backup" aria-label="Project backup">
        <div className="export-row-text">
          <span>Project backup</span>
          <small>Keep an editable backup with all original photos.</small>
        </div>
        <ProjectTransfer backup onRestored={onDone} />
      </section>
    </div>
    <div className="export-footer">
      {state.exporting ? <>
        <div className="export-progress"><span role="status">{state.progress}</span><div role="progressbar" aria-label="Export progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={state.fraction === null ? undefined : Math.round(state.fraction * 100)}><span style={state.fraction === null ? undefined : { width: `${Math.max(2, state.fraction * 100)}%` }} data-indeterminate={state.fraction === null} /></div></div>
        <button className="export-cancel" type="button" disabled={state.cancelling} onClick={state.cancel}>{state.cancelling ? 'Cancelling…' : 'Cancel export'}</button>
      </> : <div className="export-buttons">
        <button className="export-submit" type="submit" disabled={busyElsewhere || checking || indexes.length === 0 || Boolean(inspectionError) || hdrUnavailable}>{checking ? <Loader2 size={17} className="animate-spin" aria-hidden /> : single ? <Download size={17} aria-hidden /> : <Package size={17} aria-hidden />}{busyElsewhere ? 'Another project is exporting…' : action}</button>
        <button className="export-preview" type="button" aria-label="Preview on phone" title="Preview on phone" onClick={() => { useEditorView.getState().setPreviewOpen(true); onDone(); }}><Smartphone size={18} aria-hidden /></button>
      </div>}
    </div>
  </form>;
}

/** A settings line: label and hint on the left, its control on the right. */
function Row({ label, hint, htmlFor, children }: { label: string; hint?: string; htmlFor?: string; children: ReactNode }) {
  return <div className="export-row">
    <div className="export-row-text">{htmlFor ? <label htmlFor={htmlFor}>{label}</label> : <span>{label}</span>}{hint && <small>{hint}</small>}</div>
    {children}
  </div>;
}

/** Native radios styled as a segmented control, so keyboard and form semantics come for free. */
function Segments<T extends string>({ label, name, value, options, onChange, disabled, compact }: {
  label: string; name: string; value: T; options: readonly (readonly [T, string, boolean?])[]; onChange: (value: T) => void; disabled?: boolean; compact?: boolean | '3';
}) {
  return <div className="export-segments" role="radiogroup" aria-label={label} data-compact={compact === '3' ? '3' : compact ? '' : undefined}>
    {options.map(([option, text, optionDisabled]) => <label key={option}>
      <input type="radio" name={name} value={option} checked={value === option} disabled={disabled || optionDisabled} onChange={() => onChange(option)} />
      <span>{text}</span>
    </label>)}
  </div>;
}
