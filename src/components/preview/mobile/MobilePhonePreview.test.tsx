import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { newDocument, useDocumentStore } from '@/editor/documentStore';
import { useEditorSession } from '@/editor/sessionStore';
import { useEditorView } from '@/editor/viewStore';
import { PhonePreview } from '../PhonePreview';

vi.mock('@/components/SlidePreviewCanvas', () => ({ SlidePreviewCanvas: () => <canvas data-testid="slide-canvas" /> }));

function setViewport(width: number, height: number, coarse = true) {
  Object.defineProperty(window, 'innerWidth', { configurable: true, value: width });
  Object.defineProperty(window, 'innerHeight', { configurable: true, value: height });
  vi.stubGlobal('matchMedia', (query: string) => ({
    matches: query.includes('max-width: 767px') ? width <= 767 || (coarse && height <= 500) : false,
    media: query,
    onchange: null,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    addListener: vi.fn(),
    removeListener: vi.fn(),
    dispatchEvent: vi.fn(),
  }));
}

beforeEach(() => {
  setViewport(393, 852);
  const doc = { ...newDocument({ name: 'IG Portrait', width: 1080, height: 1350 }), name: 'Summer Trip' };
  useDocumentStore.setState({ doc, past: [], future: [], transaction: null, readOnlyError: null });
  useDocumentStore.getState().addSlide();
  useEditorSession.getState().selectSlide(useDocumentStore.getState().doc.slideOrder[0]);
  useEditorView.setState({ previewOpen: true });
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe('mobile PhonePreview', () => {
  it('renders edge-to-edge without device chrome and starts on the selected slide', () => {
    const secondSlideId = useDocumentStore.getState().doc.slideOrder[1];
    useEditorSession.getState().selectSlide(secondSlideId);

    const { container } = render(<PhonePreview />);
    const dialog = screen.getByRole('dialog', { name: 'Phone preview' });
    expect(dialog).toHaveAttribute('aria-modal', 'true');
    expect(container.querySelector('.studio-preview-device')).toBeNull();
    expect(screen.getByRole('heading', { name: 'Posts' })).toBeInTheDocument();
    expect(screen.getByLabelText('Slide 2 of 2')).toBeInTheDocument();

    fireEvent.keyDown(window, { key: 'ArrowLeft' });
    expect(screen.getByLabelText('Slide 1 of 2')).toBeInTheDocument();
    fireEvent.keyDown(window, { key: 'ArrowRight' });
    expect(screen.getByLabelText('Slide 2 of 2')).toBeInTheDocument();
  });

  it('switches between Feed and Profile via bottom tabs while keeping other tabs inert', () => {
    render(<PhonePreview />);
    expect(screen.getByRole('tab', { name: 'Home' })).toHaveAttribute('aria-selected', 'true');
    expect(screen.getByRole('tab', { name: 'Search' })).toHaveAttribute('aria-disabled', 'true');
    expect(screen.getByRole('tab', { name: 'Create' })).toHaveAttribute('aria-disabled', 'true');
    expect(screen.getByRole('tab', { name: 'Reels' })).toHaveAttribute('aria-disabled', 'true');

    fireEvent.click(screen.getByRole('tab', { name: 'Search' }));
    expect(screen.getByRole('heading', { name: 'Posts' })).toBeInTheDocument();

    fireEvent.click(screen.getByRole('tab', { name: 'Profile' }));
    expect(screen.getByRole('tab', { name: 'Profile' })).toHaveAttribute('aria-selected', 'true');
    expect(screen.getByRole('heading', { name: 'summer.trip' })).toBeInTheDocument();

    fireEvent.click(screen.getByRole('tab', { name: 'Home' }));
    expect(screen.getByRole('heading', { name: 'Posts' })).toBeInTheDocument();
  });

  it('toggles heart like and supports shrinking carousel dots for more than 5 slides', () => {
    for (let i = 0; i < 5; i++) useDocumentStore.getState().addSlide();
    useEditorSession.getState().selectSlide(useDocumentStore.getState().doc.slideOrder[3]);

    const { container } = render(<PhonePreview />);
    expect(screen.getByLabelText('Slide 4 of 7')).toBeInTheDocument();
    expect(container.querySelectorAll('.mprev-dot-sm').length).toBeGreaterThan(0);
    expect(container.querySelectorAll('.mprev-dot-md').length).toBeGreaterThan(0);

    const likeBtn = screen.getByRole('button', { name: 'Like' });
    expect(likeBtn).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByText('1,284 likes')).toBeInTheDocument();

    fireEvent.click(likeBtn);
    expect(screen.getByRole('button', { name: 'Unlike' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('1,285 likes')).toBeInTheDocument();
  });

  it('enters and exits fullscreen, respects document.fullscreenEnabled, and handles Escape', () => {
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: false });
    const reqFs = vi.fn(async () => undefined);
    HTMLElement.prototype.requestFullscreen = reqFs;

    render(<PhonePreview />);
    fireEvent.click(screen.getByRole('button', { name: 'Full screen' }));

    expect(reqFs).not.toHaveBeenCalled();
    expect(screen.queryByRole('tablist', { name: 'Preview navigation' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Exit full screen' })).toBeInTheDocument();

    // Escape exits fullscreen first without closing the preview dialog.
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(useEditorView.getState().previewOpen).toBe(true);
    expect(screen.getByRole('heading', { name: 'Posts' })).toBeInTheDocument();

    // Second Escape closes the preview dialog.
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(useEditorView.getState().previewOpen).toBe(false);
  });

  it('calls requestFullscreen when fullscreenEnabled is true and closes via Close preview button', () => {
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: true });
    const reqFs = vi.fn(async () => undefined);
    HTMLElement.prototype.requestFullscreen = reqFs;

    render(<PhonePreview />);
    fireEvent.click(screen.getByRole('button', { name: 'Full screen' }));
    expect(reqFs).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByRole('button', { name: 'Exit full screen' }));
    fireEvent.click(screen.getByRole('button', { name: 'Close preview' }));
    expect(useEditorView.getState().previewOpen).toBe(false);
  });

  it('opens landscape straight into immersive view with a dismissable hint and restores feed on portrait', () => {
    setViewport(852, 393);
    render(<PhonePreview />);

    expect(screen.queryByRole('tablist', { name: 'Preview navigation' })).not.toBeInTheDocument();
    expect(screen.getByText('Rotate to portrait for the feed')).toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Dismiss hint' }));
    expect(screen.queryByText('Rotate to portrait for the feed')).not.toBeInTheDocument();

    // Rotate back to portrait: feed chrome returns.
    act(() => {
      setViewport(393, 852);
      window.dispatchEvent(new Event('resize'));
    });
    expect(screen.getByRole('heading', { name: 'Posts' })).toBeInTheDocument();
    expect(screen.getByRole('tablist', { name: 'Preview navigation' })).toBeInTheDocument();
  });

  it('shows the full-bleed Story screen for tall story formats', () => {
    const storyDoc = { ...newDocument({ name: 'IG Story', width: 1080, height: 1920 }), name: 'Reel Draft' };
    useDocumentStore.setState({ doc: storyDoc, past: [], future: [], transaction: null, readOnlyError: null });
    useEditorSession.getState().selectSlide(storyDoc.slideOrder[0]);

    render(<PhonePreview />);
    expect(screen.queryByRole('heading', { name: 'Posts' })).not.toBeInTheDocument();
    expect(screen.getByText('reel.draft')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Close preview' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Full screen' })).toBeInTheDocument();
    // Stories show a reply bar, not the tab bar; the handle leads to the profile.
    expect(screen.queryByRole('tablist', { name: 'Preview navigation' })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Open profile' }));
    expect(screen.getByRole('tablist', { name: 'Preview navigation' })).toBeInTheDocument();
    expect(screen.getByRole('tab', { name: 'Profile' })).toHaveAttribute('aria-selected', 'true');
  });
});
