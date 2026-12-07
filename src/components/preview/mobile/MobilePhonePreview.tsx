import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react';
import {
  Bookmark,
  ChevronLeft,
  CircleUserRound,
  Clapperboard,
  Expand,
  Grid3x3,
  Heart,
  Home,
  MessageCircle,
  Minimize2,
  MoreHorizontal,
  Search,
  Send,
  SquarePlus,
  SquareStack,
  X,
} from 'lucide-react';
import { useEditor } from '@/store/editor';
import { SlidePreviewCanvas } from '../../SlidePreviewCanvas';
import { feedAspectRatio, GRID_RATIO, handleFor, isStoryFormat, useSlides, type PreviewMode } from '../shared';
import { InstagramDots, MobileCarousel, useAutoHide } from './MobileCarousel';
import './mobilePreview.css';

function MobileAvatar({ size, story = false }: { size: number; story?: boolean }) {
  return (
    <span
      className={`mprev-avatar${size >= 60 ? ' mprev-avatar-lg' : ''}${story ? ' mprev-avatar-story' : ''}`}
      style={{ width: size, height: size }}
      aria-hidden="true"
    >
      <span className="mprev-avatar-inner" />
    </span>
  );
}

function MobileTopNav({
  title,
  onClose,
  onFullscreen,
}: {
  title: string;
  onClose: () => void;
  onFullscreen: () => void;
}) {
  return (
    <header className="mprev-nav">
      <button type="button" className="mprev-nav-btn" aria-label="Close preview" onClick={onClose}>
        <ChevronLeft size={26} strokeWidth={2} aria-hidden />
      </button>
      <h2 className="mprev-nav-title">{title}</h2>
      <button type="button" className="mprev-nav-btn" aria-label="Full screen" title="Full screen" onClick={onFullscreen}>
        <Expand size={19} strokeWidth={2} aria-hidden />
      </button>
    </header>
  );
}

function BottomTabBar({
  mode,
  onMode,
}: {
  mode: PreviewMode;
  onMode: (mode: PreviewMode) => void;
}) {
  const inertClick = () => undefined;
  return (
    <div className="mprev-tabbar" role="tablist" aria-label="Preview navigation">
      <button
        type="button"
        role="tab"
        aria-label="Home"
        aria-selected={mode === 'feed'}
        className={`mprev-tab${mode === 'feed' ? ' mprev-tab-active' : ''}`}
        onClick={() => onMode('feed')}
      >
        <Home size={24} strokeWidth={mode === 'feed' ? 2.4 : 1.9} aria-hidden />
      </button>
      <button type="button" role="tab" aria-label="Search" aria-selected={false} aria-disabled="true" className="mprev-tab mprev-tab-inert" onClick={inertClick}>
        <Search size={24} strokeWidth={1.9} aria-hidden />
      </button>
      <button type="button" role="tab" aria-label="Create" aria-selected={false} aria-disabled="true" className="mprev-tab mprev-tab-inert" onClick={inertClick}>
        <SquarePlus size={24} strokeWidth={1.9} aria-hidden />
      </button>
      <button type="button" role="tab" aria-label="Reels" aria-selected={false} aria-disabled="true" className="mprev-tab mprev-tab-inert" onClick={inertClick}>
        <Clapperboard size={24} strokeWidth={1.9} aria-hidden />
      </button>
      <button
        type="button"
        role="tab"
        aria-label="Profile"
        aria-selected={mode === 'grid'}
        className={`mprev-tab${mode === 'grid' ? ' mprev-tab-active' : ''}`}
        onClick={() => onMode('grid')}
      >
        <CircleUserRound size={24} strokeWidth={mode === 'grid' ? 2.4 : 1.9} aria-hidden />
      </button>
    </div>
  );
}

function MobileFeedScreen({
  viewportWidth,
  index,
  onIndex,
  onClose,
  onFullscreen,
}: {
  viewportWidth: number;
  index: number;
  onIndex: (i: number) => void;
  onClose: () => void;
  onFullscreen: () => void;
}) {
  const format = useEditor((s) => s.doc.format);
  const name = useEditor((s) => s.doc.name);
  const count = useEditor((s) => s.doc.slideOrder.length);
  const [liked, setLiked] = useState(false);
  const [saved, setSaved] = useState(false);
  const [burstKey, setBurstKey] = useState(0);

  useEffect(() => {
    if (!burstKey) return;
    const timer = window.setTimeout(() => setBurstKey(0), 800);
    return () => window.clearTimeout(timer);
  }, [burstKey]);

  const handle = handleFor(name);
  const ratio = feedAspectRatio(format);
  const mediaWidth = Math.max(1, viewportWidth);
  const mediaHeight = Math.max(1, Math.round(mediaWidth / ratio));

  const onDoubleTap = useCallback(() => {
    setLiked(true);
    setBurstKey((n) => n + 1);
  }, []);

  return (
    <>
      <MobileTopNav title="Posts" onClose={onClose} onFullscreen={onFullscreen} />
      <div className="mprev-scroll">
        <div className="mprev-post-head">
          <MobileAvatar size={32} />
          <div className="mprev-post-meta">
            <span className="mprev-post-handle">{handle}</span>
          </div>
          <MoreHorizontal size={20} className="mprev-post-more" aria-hidden />
        </div>

        <MobileCarousel
          width={mediaWidth}
          height={mediaHeight}
          index={index}
          onIndex={onIndex}
          onDoubleTap={onDoubleTap}
          overlay={
            burstKey > 0 ? (
              <span key={burstKey} className="mprev-burst" aria-hidden="true">
                <Heart size={88} fill="currentColor" strokeWidth={0} className="mprev-burst-icon" />
              </span>
            ) : null
          }
        >
          {(slide, w, h) => {
            const scale = Math.max(w / format.width, h / format.height);
            return (
              <SlidePreviewCanvas
                scene={slide.scene}
                format={format}
                width={format.width * scale}
                height={format.height * scale}
                checkerboard
              />
            );
          }}
        </MobileCarousel>

        <div className="mprev-actions">
          <div className="mprev-actions-left">
            <button
              type="button"
              className="mprev-action-btn"
              aria-label={liked ? 'Unlike' : 'Like'}
              aria-pressed={liked}
              onClick={() => setLiked((v) => !v)}
            >
              <Heart
                size={24}
                strokeWidth={2}
                fill={liked ? 'currentColor' : 'none'}
                className={liked ? 'mprev-heart-liked' : undefined}
                aria-hidden
              />
            </button>
            <span className="mprev-action-static" aria-hidden="true">
              <MessageCircle size={24} strokeWidth={2} className="-scale-x-100" />
            </span>
            <span className="mprev-action-static" aria-hidden="true">
              <Send size={22} strokeWidth={2} />
            </span>
          </div>
          <InstagramDots count={count} index={index} className="mprev-dots-centered" />
          <button
            type="button"
            className="mprev-action-btn mprev-action-bookmark"
            aria-label={saved ? 'Remove bookmark' : 'Bookmark'}
            aria-pressed={saved}
            onClick={() => setSaved((v) => !v)}
          >
            <Bookmark size={24} strokeWidth={2} fill={saved ? 'currentColor' : 'none'} aria-hidden />
          </button>
        </div>

        <div className="mprev-caption">
          <p className="mprev-likes">{liked ? '1,285' : '1,284'} likes</p>
          <p>
            <span className="mprev-handle-inline">{handle}</span>
            {name || 'Untitled'}
          </p>
          <p className="mprev-comments">View all 24 comments</p>
          <p className="mprev-time">Just now</p>
        </div>
      </div>
    </>
  );
}

function MobileStoryScreen({
  viewportWidth,
  viewportHeight,
  index,
  onIndex,
  onClose,
  onFullscreen,
  onProfile,
}: {
  viewportWidth: number;
  viewportHeight: number;
  index: number;
  onIndex: (i: number) => void;
  onClose: () => void;
  onFullscreen: () => void;
  onProfile: () => void;
}) {
  const format = useEditor((s) => s.doc.format);
  const name = useEditor((s) => s.doc.name);
  const count = useEditor((s) => s.doc.slideOrder.length);
  const stageRef = useRef<HTMLDivElement>(null);
  const [stageSize, setStageSize] = useState({ w: viewportWidth, h: Math.max(1, viewportHeight - 50) });

  useLayoutEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const measure = () => {
      const w = el.clientWidth || viewportWidth;
      const h = el.clientHeight || Math.max(1, viewportHeight - 50);
      setStageSize((old) => (old.w === w && old.h === h ? old : { w, h }));
    };
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, [viewportHeight, viewportWidth]);

  return (
    <div ref={stageRef} className="mprev-story">
      <MobileCarousel
        width={stageSize.w}
        height={stageSize.h}
        index={index}
        onIndex={onIndex}
        showCounter={false}
      >
        {(slide, w, h) => {
          const scale = Math.max(w / format.width, h / format.height);
          return (
            <SlidePreviewCanvas
              scene={slide.scene}
              format={format}
              width={format.width * scale}
              height={format.height * scale}
              checkerboard
            />
          );
        }}
      </MobileCarousel>

      <div className="mprev-story-overlay">
        <div className="mprev-story-bars" aria-label={`Slide ${index + 1} of ${count}`}>
          {Array.from({ length: count }, (_, i) => (
            <span key={i} className={`mprev-story-bar${i <= index ? ' mprev-story-bar-filled' : ''}`} />
          ))}
        </div>
        <div className="mprev-story-head">
          {/* As in the story viewer, the avatar and handle lead to the profile. */}
          <button type="button" className="mprev-story-profile" aria-label="Open profile" onClick={onProfile}>
            <MobileAvatar size={32} story />
            <span className="mprev-story-handle">{handleFor(name)}</span>
          </button>
          <span className="mprev-story-time">1m</span>
          <div className="mprev-story-actions">
            <button type="button" className="mprev-story-btn" aria-label="Full screen" title="Full screen" onClick={onFullscreen}>
              <Expand size={19} strokeWidth={2} aria-hidden />
            </button>
            <button type="button" className="mprev-story-btn" aria-label="Close preview" onClick={onClose}>
              <X size={24} strokeWidth={2} aria-hidden />
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

/** The story viewer has a reply bar instead of the tab bar. Decorative, like the feed's counts. */
function StoryReplyBar() {
  return (
    <div className="mprev-story-reply" aria-hidden="true">
      <span className="mprev-story-reply-field">Send message</span>
      <Heart size={24} strokeWidth={1.9} />
      <Send size={23} strokeWidth={1.9} />
    </div>
  );
}

function MobileCoverTile({ width }: { width: number }) {
  const slides = useSlides();
  const format = useEditor((s) => s.doc.format);
  const first = slides[0];
  if (!first) return null;
  const height = width / GRID_RATIO;
  const scale = Math.max(width / format.width, height / format.height);
  return (
    <div className="mprev-tile">
      <div className="mprev-tile-canvas">
        <SlidePreviewCanvas
          scene={first.scene}
          format={format}
          width={format.width * scale}
          height={format.height * scale}
          checkerboard
        />
      </div>
      {slides.length > 1 && <SquareStack size={16} className="mprev-tile-badge" aria-label="Carousel" />}
    </div>
  );
}

function MobileProfileScreen({
  viewportWidth,
  onClose,
  onFullscreen,
}: {
  viewportWidth: number;
  onClose: () => void;
  onFullscreen: () => void;
}) {
  const name = useEditor((s) => s.doc.name);
  const handle = handleFor(name);
  const tileW = Math.max(1, (viewportWidth - 4) / 3);

  return (
    <>
      <MobileTopNav title={handle} onClose={onClose} onFullscreen={onFullscreen} />
      <div className="mprev-scroll">
        <div className="mprev-profile-head">
          <MobileAvatar size={78} />
          <div className="mprev-stats">
            {([['48', 'posts'], ['2,031', 'followers'], ['312', 'following']] as const).map(([n, label]) => (
              <span key={label}>
                <span className="mprev-stat-num">{n}</span>
                <span className="mprev-stat-label">{label}</span>
              </span>
            ))}
          </div>
        </div>

        <div className="mprev-bio">
          <span className="mprev-bio-name">{name || 'Untitled'}</span>
          <span className="mprev-bio-sub">Made with Open-SCRL</span>
        </div>

        <div className="mprev-profile-btns" aria-hidden="true">
          <span className="mprev-profile-btn">Edit profile</span>
          <span className="mprev-profile-btn">Share profile</span>
        </div>

        <div className="mprev-profile-tabs" aria-hidden="true">
          <span className="mprev-profile-tab mprev-profile-tab-active">
            <Grid3x3 size={22} strokeWidth={2} />
          </span>
          <span className="mprev-profile-tab">
            <SquareStack size={22} strokeWidth={1.8} />
          </span>
        </div>

        <div className="mprev-grid">
          <MobileCoverTile width={tileW} />
          {Array.from({ length: 8 }, (_, i) => (
            <span key={i} className={`mprev-tile mprev-tile-p${i % 4}`} aria-hidden="true" />
          ))}
        </div>
      </div>
    </>
  );
}

function MobileImmersiveView({
  viewportWidth,
  viewportHeight,
  index,
  onIndex,
  userFullscreen,
  isLandscape,
  hintDismissed,
  onDismissHint,
  onExitFullscreen,
  onClose,
}: {
  viewportWidth: number;
  viewportHeight: number;
  index: number;
  onIndex: (i: number) => void;
  userFullscreen: boolean;
  isLandscape: boolean;
  hintDismissed: boolean;
  onDismissHint: () => void;
  onExitFullscreen: () => void;
  onClose: () => void;
}) {
  const format = useEditor((s) => s.doc.format);
  const count = useEditor((s) => s.doc.slideOrder.length);
  const [overlayVisible, setOverlayVisible] = useState(true);
  const [dragging, setDragging] = useState(false);
  const [hudPulse, setHudPulse] = useState(0);

  const hudVisible = useAutoHide(index * 1000 + hudPulse, dragging);
  const showRotateHint = isLandscape && !userFullscreen && !hintDismissed;

  const onSwipeActivity = useCallback((active: boolean) => {
    setDragging(active);
    setHudPulse((n) => n + 1);
  }, []);

  const onTap = useCallback(() => {
    setOverlayVisible((v) => !v);
    setHudPulse((n) => n + 1);
  }, []);

  return (
    <div className="mprev-immersive">
      <MobileCarousel
        width={Math.max(1, viewportWidth)}
        height={Math.max(1, viewportHeight)}
        index={index}
        onIndex={onIndex}
        immersive
        counterClassName="mprev-imm-counter"
        counterVisible={hudVisible}
        onSwipeActivity={onSwipeActivity}
        onTap={onTap}
      >
        {(slide, w, h) => {
          // Contain-fit so the full slide is visible edge-to-edge on black without cropping.
          const scale = Math.min(w / format.width, h / format.height);
          return (
            <SlidePreviewCanvas
              scene={slide.scene}
              format={format}
              width={format.width * scale}
              height={format.height * scale}
              checkerboard
            />
          );
        }}
      </MobileCarousel>

      <div className={`mprev-imm-top${overlayVisible ? '' : ' mprev-imm-top-hidden'}`} aria-hidden={!overlayVisible}>
        {userFullscreen ? (
          <button
            type="button"
            className="mprev-imm-btn"
            tabIndex={overlayVisible ? 0 : -1}
            onClick={onExitFullscreen}
          >
            <Minimize2 size={15} strokeWidth={2} aria-hidden />
            Exit full screen
          </button>
        ) : (
          <button
            type="button"
            className="mprev-imm-btn"
            aria-label="Close preview"
            tabIndex={overlayVisible ? 0 : -1}
            onClick={onClose}
          >
            <ChevronLeft size={18} strokeWidth={2.2} aria-hidden />
            Close
          </button>
        )}
      </div>

      {count > 1 && (
        <div className={`mprev-imm-dots${hudVisible ? '' : ' mprev-imm-dots-hidden'}`}>
          <InstagramDots count={count} index={index} onDark />
        </div>
      )}

      {showRotateHint && (
        <div className={`mprev-rotate-hint${count > 1 && hudVisible ? ' mprev-rotate-hint-above-dots' : ''}`} role="status">
          <span>Rotate to portrait for the feed</span>
          <button type="button" className="mprev-rotate-dismiss" aria-label="Dismiss hint" onClick={onDismissHint}>
            <X size={14} strokeWidth={2.2} aria-hidden />
          </button>
        </div>
      )}
    </div>
  );
}

export function MobilePhonePreview({
  mode,
  onMode,
  index,
  onIndex,
  onClose,
}: {
  mode: PreviewMode;
  onMode: (mode: PreviewMode) => void;
  index: number;
  onIndex: (next: number | ((i: number) => number)) => void;
  onClose: () => void;
}) {
  const format = useEditor((s) => s.doc.format);
  const count = useEditor((s) => s.doc.slideOrder.length);
  const root = useRef<HTMLDivElement>(null);
  const enteredNativeFs = useRef(false);

  const [viewport, setViewport] = useState({ w: window.innerWidth, h: window.innerHeight });
  const [userFullscreen, setUserFullscreen] = useState(false);
  const [hintDismissed, setHintDismissed] = useState(false);

  const story = isStoryFormat(format);
  const isLandscape = viewport.w > viewport.h;
  const immersive = userFullscreen || isLandscape;

  // Reset the rotate hint when returning to portrait so rotating later shows it again.
  useEffect(() => {
    if (!isLandscape) setHintDismissed(false);
  }, [isLandscape]);

  useLayoutEffect(() => {
    const el = root.current;
    const measure = () => {
      const w = el?.clientWidth || window.innerWidth;
      const h = el?.clientHeight || window.innerHeight;
      setViewport((old) => (old.w === w && old.h === h ? old : { w, h }));
    };
    measure();
    window.addEventListener('resize', measure);
    if (!el || typeof ResizeObserver === 'undefined') {
      return () => window.removeEventListener('resize', measure);
    }
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => {
      window.removeEventListener('resize', measure);
      observer.disconnect();
    };
  }, []);

  const enterFullscreen = useCallback(() => {
    setUserFullscreen(true);
    if (document.fullscreenEnabled && root.current && document.fullscreenElement !== root.current) {
      void root.current.requestFullscreen?.().catch(() => undefined);
    }
  }, []);

  const exitFullscreen = useCallback(() => {
    setUserFullscreen(false);
    if (document.fullscreenElement === root.current) {
      void document.exitFullscreen?.().catch(() => undefined);
    }
  }, []);

  useEffect(() => {
    const el = root.current;
    const onFullscreenChange = () => {
      if (document.fullscreenElement === el) {
        enteredNativeFs.current = true;
      } else if (enteredNativeFs.current) {
        enteredNativeFs.current = false;
        setUserFullscreen(false);
      }
    };
    document.addEventListener('fullscreenchange', onFullscreenChange);
    return () => {
      document.removeEventListener('fullscreenchange', onFullscreenChange);
      if (document.fullscreenElement === el) {
        void document.exitFullscreen?.().catch(() => undefined);
      }
    };
  }, []);

  // Move focus into the modal dialog on mount and restore it on close.
  useEffect(() => {
    const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    root.current?.focus({ preventScroll: true });
    return () => {
      if (opener?.isConnected) opener.focus();
    };
  }, []);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // Capture phase, so editor shortcuts never see keys while the preview is open.
      if (e.key === 'Escape') {
        if (userFullscreen) exitFullscreen();
        else onClose();
      } else if (e.key === 'ArrowRight') {
        onIndex((i) => Math.min(count - 1, i + 1));
      } else if (e.key === 'ArrowLeft') {
        onIndex((i) => Math.max(0, i - 1));
      } else if ((e.key === 'f' || e.key === 'F') && !e.metaKey && !e.ctrlKey && !e.altKey) {
        if (userFullscreen) exitFullscreen();
        else enterFullscreen();
      } else {
        return;
      }
      e.preventDefault();
      e.stopPropagation();
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [count, enterFullscreen, exitFullscreen, onClose, onIndex, userFullscreen]);

  const darkShell = immersive || (mode === 'feed' && story);

  return (
    <div
      ref={root}
      tabIndex={-1}
      className={`mprev${darkShell ? ' mprev-dark' : ''}`}
      role="dialog"
      aria-modal="true"
      aria-label="Phone preview"
    >
      {immersive ? (
        <MobileImmersiveView
          viewportWidth={viewport.w}
          viewportHeight={viewport.h}
          index={index}
          onIndex={onIndex}
          userFullscreen={userFullscreen}
          isLandscape={isLandscape}
          hintDismissed={hintDismissed}
          onDismissHint={() => setHintDismissed(true)}
          onExitFullscreen={exitFullscreen}
          onClose={onClose}
        />
      ) : (
        <>
          {mode === 'grid' ? (
            <MobileProfileScreen viewportWidth={viewport.w} onClose={onClose} onFullscreen={enterFullscreen} />
          ) : story ? (
            <MobileStoryScreen
              viewportWidth={viewport.w}
              viewportHeight={viewport.h}
              index={index}
              onIndex={onIndex}
              onClose={onClose}
              onFullscreen={enterFullscreen}
              onProfile={() => onMode('grid')}
            />
          ) : (
            <MobileFeedScreen
              viewportWidth={viewport.w}
              index={index}
              onIndex={onIndex}
              onClose={onClose}
              onFullscreen={enterFullscreen}
            />
          )}
          {mode === 'feed' && story ? <StoryReplyBar /> : <BottomTabBar mode={mode} onMode={onMode} />}
        </>
      )}
    </div>
  );
}
