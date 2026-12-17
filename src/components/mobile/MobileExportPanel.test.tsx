import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { useEditorView } from '@/editor/viewStore';
import { DEFAULT_EXPORT_SETTINGS, useExport } from '@/editor/exportStore';
import { hdrCapabilities } from '@/export/hdr';
import { inspectSlideVideo } from '@/export/video';
import { useEditorShellEvents } from '@/app/shells/shared/useEditorShell';
import { buildActions } from '@/app/actions';
import { MobileExportPanel } from './MobileExportPanel';

vi.mock('@/lib/export', () => ({ exportInstagramCarousel: vi.fn(), exportSlide: vi.fn() }));
// Actual panorama pixels are covered in e2e/export.spec.ts.
vi.mock('@/components/SlidePreviewCanvas', () => ({ SlidePreviewCanvas: () => null }));
vi.mock('@/export/video', () => ({ inspectSlideVideo: vi.fn() }));
vi.mock('@/export/hdr', () => ({ hdrCapabilities: vi.fn() }));
const exportCarousel = vi.fn(async () => undefined);
const exportCurrentSlide = vi.fn(async () => undefined);
const cancel = vi.fn();
const inspect = vi.mocked(inspectSlideVideo);
const mockHdr = vi.mocked(hdrCapabilities);

beforeEach(() => {
  const doc = newDocument({ name: 'Trip', width: 1080, height: 1350 });
  useDocumentStore.setState({ doc, past: [], future: [], transaction: null, readOnlyError: null });
  useEditorSession.getState().selectSlide(doc.slideOrder[0]);
  useEditorView.setState({ previewOpen: false });
  vi.clearAllMocks();
  inspect.mockResolvedValue({ animated: false, duration: 3 });
  mockHdr.mockResolvedValue({ hdr: true });
  useExport.setState({
    projectId: doc.id, exporting: false, cancelling: false, progress: '', fraction: null, error: null,
    outcome: 'idle', lastFiles: [], lastHDRReport: null, settings: DEFAULT_EXPORT_SETTINGS,
    exportCarousel, exportCurrentSlide, cancel,
  });
});
afterEach(() => {
  cleanup();
  useEditorSession.getState().setOverlay(null);
  vi.restoreAllMocks();
});
const ready = async () => { await waitFor(() => expect(screen.getByRole('button', { name: 'Export carousel' })).toBeEnabled()); };

describe('full-screen mobile export page', () => {
  it('renders as a modal dialog and closes on Close button or Escape', async () => {
    const onDone = vi.fn();
    render(<MobileExportPanel onDone={onDone} />);
    await ready();
    expect(screen.getByRole('dialog', { name: 'Export' })).toHaveAttribute('aria-modal', 'true');
    expect(screen.queryByRole('button', { name: 'Backup project' })).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Close Export' }));
    expect(onDone).toHaveBeenCalledTimes(1);

    fireEvent.keyDown(window, { key: 'Escape' });
    expect(onDone).toHaveBeenCalledTimes(2);
  });

  it('passes JPEG quality, resolution, and file name into carousel and single-slide jobs', async () => {
    render(<MobileExportPanel onDone={vi.fn()} />);
    await ready();
    fireEvent.click(screen.getByRole('radio', { name: 'JPEG' }));
    fireEvent.click(screen.getByRole('radio', { name: '2×' }));
    fireEvent.change(screen.getByRole('slider', { name: /JPEG quality/ }), { target: { value: '80' } });
    expect(screen.getByText('1 JPEG · 2160 × 2700 · ZIP')).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText('Export file name'), { target: { value: 'Summer' } });
    fireEvent.click(screen.getByRole('button', { name: 'Export carousel' }));
    expect(exportCarousel).toHaveBeenCalledWith(expect.objectContaining({
      format: 'jpeg', quality: .8, pixelRatio: 2, fileName: 'Summer', slideIndexes: [0],
    }));

    fireEvent.click(screen.getByRole('radio', { name: 'This slide' }));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Save this slide' })).toBeEnabled());
    expect(screen.getByText('1 JPEG · 2160 × 2700')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Save this slide' }));
    expect(exportCurrentSlide).toHaveBeenCalledWith(expect.objectContaining({ format: 'jpeg', quality: .8, pixelRatio: 2 }));
    expect(useDocumentStore.getState().doc.format).toMatchObject({ width: 1080, height: 1350 });
  });

  it('requires a selected slide in Choose mode and preserves original indices', async () => {
    useDocumentStore.getState().addSlide();
    render(<MobileExportPanel onDone={vi.fn()} />);
    await ready();
    fireEvent.click(screen.getByRole('radio', { name: 'Choose slides' }));
    fireEvent.click(screen.getByRole('button', { name: 'Clear' }));
    expect(screen.getByRole('button', { name: 'Export selected slides' })).toBeDisabled();
    fireEvent.click(screen.getByRole('checkbox', { name: 'Slide 2' }));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Export selected slides' })).toBeEnabled());
    fireEvent.click(screen.getByRole('button', { name: 'Export selected slides' }));
    expect(exportCarousel).toHaveBeenCalledWith(expect.objectContaining({ slideIndexes: [1] }));
  });

  it('lets animations become still frames and enables image options for that output', async () => {
    inspect.mockResolvedValue({ animated: true, duration: 3 });
    render(<MobileExportPanel onDone={vi.fn()} />);
    await ready();
    expect(screen.getByRole('radio', { name: '2×' })).toBeDisabled();
    expect(screen.getByText('1 MP4 · 1080 × 1350 · ZIP')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('radio', { name: 'Still' }));
    expect(screen.getByRole('radio', { name: '2×' })).toBeEnabled();
    fireEvent.click(screen.getByRole('button', { name: 'Export carousel' }));
    expect(exportCarousel).toHaveBeenCalledWith(expect.objectContaining({ animation: 'still' }));
  });

  it('shows the HDR note only when HDR is selected or unsupported', async () => {
    render(<MobileExportPanel onDone={vi.fn()} />);
    await ready();
    await waitFor(() => expect(screen.getByRole('radio', { name: 'HDR' })).toBeEnabled());
    expect(screen.queryByText(/gain map/i)).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole('radio', { name: 'HDR' }));
    expect(screen.getByText(/gain map/i)).toBeInTheDocument();

    cleanup();
    mockHdr.mockResolvedValue({ hdr: false, error: 'WebGL2 required for HDR.' });
    useExport.setState({ settings: DEFAULT_EXPORT_SETTINGS });
    render(<MobileExportPanel onDone={vi.fn()} />);
    await ready();
    expect(await screen.findByText('WebGL2 required for HDR.')).toBeInTheDocument();
    expect(screen.getByRole('radio', { name: 'HDR' })).toBeDisabled();
  });

  it('wraps keyboard focus and blocks editor commands behind the Export overlay', async () => {
    function Shell() {
      useEditorShellEvents();
      const overlay = useEditorSession((s) => s.overlay);
      return overlay === 'export' ? <MobileExportPanel onDone={() => useEditorSession.getState().setOverlay(null)} /> : null;
    }
    render(<Shell />);
    act(() => buildActions().find((a) => a.id === 'export-carousel')!.run());
    await ready();
    const first = screen.getByRole('button', { name: 'Close Export' });
    const last = screen.getByRole('button', { name: 'Export carousel' });
    first.focus();
    fireEvent.keyDown(window, { key: 'Tab', shiftKey: true });
    expect(last).toHaveFocus();
    fireEvent.keyDown(window, { key: 'Tab' });
    expect(first).toHaveFocus();
    fireEvent.keyDown(window, { key: 'r' });
    expect(useDocumentStore.getState().doc.layers).toEqual({});
    fireEvent.keyDown(window, { key: 'Escape' });
    fireEvent.keyDown(window, { key: 'r' });
    expect(Object.keys(useDocumentStore.getState().doc.layers)).toHaveLength(1);
  });

  it('isolates progress, HDR results and Share after switching projects mid-export', async () => {
    useExport.setState({ exporting: true, progress: 'Trip progress' });
    render(<MobileExportPanel onDone={vi.fn()} />);
    expect(screen.getByText('Trip progress')).toBeInTheDocument();
    act(() => useDocumentStore.setState({ doc: newDocument() }));
    expect(screen.queryByText('Trip progress')).toBeNull();
    expect(screen.queryByText('Cancel export')).toBeNull();
    act(() => useExport.setState({ exporting: false, outcome: 'complete', lastFiles: [new File(['trip'], 'trip.png')],
      lastHDRReport: { hdrSlides: [0], sdrSlides: [], videoSlides: [] } }));
    await ready();
    expect(screen.queryByText(/download is ready|Share image|HDR: slide/)).toBeNull();
  });

  it('returns from preview with the same scope and restores focus', async () => {
    const onDone = vi.fn();
    render(<MobileExportPanel onDone={onDone} />);
    await ready();
    fireEvent.click(screen.getByRole('radio', { name: 'This slide' }));
    fireEvent.click(screen.getByRole('button', { name: 'Preview on phone' }));
    expect(useEditorView.getState().previewOpen).toBe(true);
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(onDone).not.toHaveBeenCalled();
    act(() => useEditorView.getState().setPreviewOpen(false));
    expect(screen.getByRole('button', { name: 'Preview on phone' })).toHaveFocus();
    expect(screen.getByRole('radio', { name: 'This slide' })).toBeChecked();
  });

  it('keeps cancellation available while export settings are locked', () => {
    useExport.setState({ exporting: true, progress: 'Slide 2/4 · image', fraction: .25 });
    render(<MobileExportPanel onDone={vi.fn()} />);
    expect(screen.getByRole('status')).toHaveTextContent('Slide 2/4 · image');
    expect(screen.getByRole('progressbar')).toHaveAttribute('aria-valuenow', '25');
    expect(screen.getByRole('radio', { name: 'JPEG' })).toBeDisabled();
    expect(screen.getByRole('radio', { name: 'This slide' })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel export' }));
    expect(cancel).toHaveBeenCalledOnce();
  });

  it('shows the done result card with Share images and Done actions', async () => {
    const onDone = vi.fn();
    const shareMock = vi.fn(async () => undefined);
    const canShareMock = vi.fn(() => true);
    Object.defineProperty(navigator, 'canShare', { configurable: true, value: canShareMock });
    Object.defineProperty(navigator, 'share', { configurable: true, value: shareMock });

    render(<MobileExportPanel onDone={onDone} />);
    await ready();

    const files = [
      new File([new Uint8Array([1])], 'Trip_01.png', { type: 'image/png' }),
      new File([new Uint8Array([2])], 'Trip_02.png', { type: 'image/png' }),
    ];
    act(() => {
      useExport.setState({
        outcome: 'complete',
        lastFiles: files,
        lastHDRReport: { hdrSlides: [0], sdrSlides: [1], videoSlides: [] },
      });
    });

    expect(screen.getByRole('status')).toHaveTextContent('Your download is ready.');
    expect(screen.getByText('HDR: slide 1 · Standard: slide 2')).toBeInTheDocument();
    const shareBtn = screen.getByRole('button', { name: 'Share images' });
    fireEvent.click(shareBtn);
    expect(shareMock).toHaveBeenCalledWith({ files });

    // Singular label for a single file.
    act(() => { useExport.setState({ lastFiles: [files[0]] }); });
    expect(screen.getByRole('button', { name: 'Share image' })).toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Done' }));
    expect(onDone).toHaveBeenCalledOnce();
  });

  it('offers retry when media inspection fails', async () => {
    inspect.mockRejectedValueOnce(new Error('Unreadable media'));
    render(<MobileExportPanel onDone={vi.fn()} />);
    await screen.findByRole('alert');
    expect(screen.getByRole('button', { name: 'Export carousel' })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: 'Retry check' }));
    await ready();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });
});
