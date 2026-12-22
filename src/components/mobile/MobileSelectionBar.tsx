import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ComponentType, type KeyboardEvent as ReactKeyboardEvent, type RefObject } from 'react';
import {
  Check,
  ChevronDown,
  ChevronsDown,
  ChevronsUp,
  ChevronUp,
  Copy,
  Eye,
  EyeOff,
  Scan,
  Eraser,
  Group as GroupIcon,
  Image as ImageIcon,
  ImagePlus,
  Layers,
  Lock,
  LockOpen,
  MoreHorizontal,
  Palette,
  Replace,
  Scissors,
  SlidersHorizontal,
  Square,
  Trash2,
  Type,
  Ungroup as UngroupIcon,
} from 'lucide-react';
import { useEditor } from '@/store/editor';
import { useEditorSession } from '@/editor/sessionStore';
import { buildActions } from '@/app/actions';
import { ALIGN_BUTTONS } from '@/components/inspector/SelectionInspector';
import { expandToGroups, selectionSlideId, selectionUnits } from '@/core/document/selectors';
import type { Layer, ProjectDocumentV2 } from '@/types';
import { mobileHaptic } from '@/lib/mobileHaptics';
import { useBackLayer } from '@/lib/backStack';

type Icon = ComponentType<{ size?: number; strokeWidth?: number; 'aria-hidden'?: boolean }>;

/** Names the selection for the chip at the left of the bar: "Photo", "Text", "Shape", "Group", "3 layers". */
function describeSelection(doc: ProjectDocumentV2, layers: Layer[], ids: string[]): { label: string; Icon: Icon } {
  if (layers.length === 1) {
    const kind = layers[0].kind;
    return { label: { image: 'Photo', text: 'Text', shape: 'Shape' }[kind], Icon: { image: ImageIcon, text: Type, shape: Square }[kind] };
  }
  const oneGroup = selectionUnits(doc, ids).length === 1 && layers.every((l) => l.groupId && l.groupId === layers[0].groupId);
  return oneGroup ? { label: 'Group', Icon: GroupIcon } : { label: `${layers.length} layers`, Icon: Layers };
}

/** Matches `reorderLayers`: expands selected groups and separates single-step moves from jumps to the ends. */
function stackEdges(doc: ProjectDocumentV2, ids: string[]) {
  const slideId = selectionSlideId(doc, ids);
  const order = slideId ? doc.slides[slideId]?.layerOrder ?? [] : [];
  const members = slideId ? expandToGroups(doc, ids) : [];
  if (!members.length) return { canFront: false, canForward: false, canBackward: false, canBack: false };
  const picked = new Set(members);
  const count = members.length;
  const atFront = order.slice(order.length - count).every((id) => picked.has(id));
  const atBack = order.slice(0, count).every((id) => picked.has(id));
  const lastIndex = order.indexOf(members[members.length - 1]);
  const firstIndex = order.indexOf(members[0]);
  return {
    canFront: !atFront,
    canForward: lastIndex >= 0 && lastIndex < order.length - 1,
    canBackward: firstIndex > 0,
    canBack: !atBack,
  };
}

const MORE_LABEL = 'More actions';

/** One command in the More sheet. `text` is a visible short label when it differs from the accessible one. */
interface MoreItem { label: string; text?: string; Icon: Icon; onSelect: () => void; disabled?: boolean }

const ALIGN_ACTIONS = { left: 'align-left', centerX: 'align-center', right: 'align-right', top: 'align-top', centerY: 'align-middle', bottom: 'align-bottom' } as const;
const ALIGN_LABELS = { left: 'Align left', centerX: 'Align center', right: 'Align right', top: 'Align top', centerY: 'Align middle', bottom: 'Align bottom' } as const;

/**
 * The More actions sheet: stacking and alignment rows that stay open between taps, then one-shot commands.
 * It sits above the bar, or beside it when the bar is the landscape rail.
 */
function MoreSheet({ stack, align, items, trigger, onClose }: { stack: MoreItem[]; align: MoreItem[]; items: MoreItem[]; trigger: RefObject<HTMLButtonElement | null>; onClose: (refocus: boolean) => void }) {
  const ref = useRef<HTMLDivElement>(null);
  useBackLayer(true, () => onClose(true));

  useEffect(() => { ref.current?.focus({ preventScroll: true }); }, []);

  // Reaching the top or bottom of the stack disables the button that has focus; keep the keyboard inside the sheet.
  useLayoutEffect(() => {
    const active = document.activeElement;
    if (active instanceof HTMLButtonElement && active.disabled && ref.current?.contains(active)) ref.current.focus({ preventScroll: true });
  });

  useEffect(() => {
    const onDown = (event: PointerEvent) => {
      const target = event.target as Node;
      // A tap on More itself is not an outside tap, so its click can toggle the sheet shut.
      if (!ref.current?.contains(target) && !trigger.current?.contains(target)) onClose(false);
    };
    window.addEventListener('pointerdown', onDown, true);
    return () => window.removeEventListener('pointerdown', onDown, true);
  }, [onClose, trigger]);

  const onKeyDown = (event: ReactKeyboardEvent) => {
    // Editor shortcuts listen on window; none of them should run from inside the sheet.
    event.stopPropagation();
    if (event.key === 'Escape') { event.preventDefault(); onClose(true); return; }
    if (event.key === 'Tab') { onClose(true); return; }
    const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key];
    if (!step && event.key !== 'Home' && event.key !== 'End') return;
    event.preventDefault();
    const buttons = [...(ref.current?.querySelectorAll<HTMLButtonElement>('[role="menuitem"]:not(:disabled)') ?? [])];
    const at = buttons.indexOf(document.activeElement as HTMLButtonElement);
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? buttons.length - 1 : at < 0 ? (step === 1 ? 0 : buttons.length - 1) : (at + step! + buttons.length) % buttons.length;
    buttons[next]?.focus();
  };

  const row = (label: string, entries: MoreItem[], className: string) => (
    <div role="group" aria-label={label} className={`mobile-more-row ${className}`}>
      {entries.map(({ label: name, text, Icon, onSelect, disabled }) => (
        <button key={name} type="button" role="menuitem" tabIndex={-1} aria-label={name} disabled={disabled} onClick={onSelect}>
          <Icon size={20} strokeWidth={1.9} aria-hidden />
          {text && <span>{text}</span>}
        </button>
      ))}
    </div>
  );

  return (
    <div ref={ref} role="menu" aria-label={MORE_LABEL} tabIndex={-1} className="mobile-more" onKeyDown={onKeyDown} onContextMenu={(event) => event.preventDefault()}>
      {row('Stack', stack, 'mobile-more-stack')}
      {row('Align', align, 'mobile-more-align')}
      <div className="mobile-more-items">
        {items.map(({ label, Icon, onSelect, disabled }) => (
          <button key={label} type="button" role="menuitem" tabIndex={-1} className="menu-item" disabled={disabled} onClick={() => { onClose(true); onSelect(); }}>
            <span className="menu-item-icon flex w-5 shrink-0 items-center justify-center text-ink-dim"><Icon size={18} strokeWidth={1.9} aria-hidden /></span>
            <span className="truncate">{label}</span>
          </button>
        ))}
      </div>
    </div>
  );
}

interface BarAction { Icon: Icon; label: string; onClick: () => void; disabled?: boolean; tone?: 'default' | 'accent' | 'danger' }

const barButton = 'mobile-selbar-btn flex h-14 min-w-0 touch-manipulation select-none flex-col items-center justify-center gap-1 rounded-xl text-[11px] font-medium leading-none transition-colors duration-150 active:bg-bg-hover disabled:pointer-events-none disabled:opacity-35';

function BarButton({ Icon, label, onClick, disabled, tone = 'default' }: BarAction) {
  const color = { default: 'text-ink-dim active:text-ink', accent: 'text-accent', danger: 'text-danger active:bg-red-500/15' }[tone];
  return (
    <button type="button" disabled={disabled} className={`${barButton} ${color}`} onClick={onClick}>
      <Icon size={22} strokeWidth={1.8} aria-hidden />
      <span className="whitespace-nowrap">{label}</span>
    </button>
  );
}

/** Contextual actions for the selected layer(s); replaces the dock while something is selected. */
export function MobileSelectionBar({ onEdit, onReplacePhoto, onLayers }: { onLayers?: () => void; onEdit: () => void; onReplacePhoto: () => void }) {
  const doc = useEditor((s) => s.doc);
  const selectedIds = useEditorSession((s) => s.selectedLayerIds);
  // Actions read the stores when they run, so one lookup table serves every render.
  const actions = useMemo(() => new Map(buildActions().map((action) => [action.id, action])), []);
  const moreButton = useRef<HTMLButtonElement>(null);

  const ids = selectedIds.filter((id) => !!doc.layers[id]);
  const selectionKey = `${doc.id}:${ids.join(',')}`;
  // The sheet belongs to the selection it was opened for, so a different selection closes it.
  const [moreFor, setMoreFor] = useState<string | null>(null);
  const moreOpen = ids.length > 0 && moreFor === selectionKey;
  if (moreFor !== null && !moreOpen) setMoreFor(null);
  if (!ids.length) return null;

  const layers = ids.map((id) => doc.layers[id]);
  const { label, Icon } = describeSelection(doc, layers, ids);
  const allLocked = layers.every((l) => l.locked);
  const allVisible = layers.every((l) => l.visible);
  const only = layers.length === 1 ? layers[0] : null;
  const photo = only?.kind === 'image' ? only : null;
  const { canFront, canForward, canBackward, canBack } = stackEdges(doc, ids);
  const canAlign = selectionUnits(doc, ids).some((unit) => !unit.ids.some((lid) => doc.layers[lid]?.locked));
  const can = (id: string) => !!actions.get(id) && (actions.get(id)?.enabled?.() ?? true);
  const run = (id: string) => {
    if (can(id)) actions.get(id)?.run();
  };
  const closeMore = (refocus: boolean) => {
    setMoreFor(null);
    if (refocus) moreButton.current?.focus({ preventScroll: true });
  };

  // Five fixed slots per kind. Delete is always fourth and More fifth, so neither moves under the thumb.
  const lock: BarAction = { Icon: allLocked ? LockOpen : Lock, label: allLocked ? 'Unlock' : 'Lock', onClick: () => run('toggle-lock') };
  const edit: BarAction = { Icon: SlidersHorizontal, label: 'Edit', tone: 'accent', onClick: onEdit };
  const duplicate: BarAction = { Icon: Copy, label: 'Duplicate', disabled: !can('duplicate-layer'), onClick: () => run('duplicate-layer') };
  const group: BarAction = can('group')
    ? { Icon: GroupIcon, label: 'Group', onClick: () => run('group') }
    : { Icon: UngroupIcon, label: 'Ungroup', disabled: !can('ungroup'), onClick: () => run('ungroup') };
  const slots: BarAction[] = photo
    ? photo.assetId
      ? [edit, { Icon: Replace, label: 'Replace', onClick: onReplacePhoto }, duplicate]
      : [{ Icon: ImagePlus, label: 'Add photo', tone: 'accent', onClick: onReplacePhoto }, { ...edit, tone: 'default' }, duplicate]
    : only?.kind === 'text'
      ? [{ Icon: Type, label: 'Edit text', tone: 'accent', onClick: () => useEditorSession.getState().requestTextEdit(only.id, doc.id) }, { Icon: Palette, label: 'Style', onClick: onEdit }, duplicate]
      : only
        ? [edit, duplicate, lock]
        : [group, { ...edit, tone: 'default' }, duplicate];

  const command = (label: string, Icon: Icon, id: string, extra: Partial<MoreItem> = {}): MoreItem => ({
    label, Icon, onSelect: () => run(id), ...extra, disabled: !can(id) || extra.disabled,
  });
  const stack = [
    command('Bring to front', ChevronsUp, 'bring-front', { text: 'Front', disabled: !canFront }),
    command('Forward', ChevronUp, 'bring-forward', { text: 'Forward', disabled: !canForward }),
    command('Backward', ChevronDown, 'send-backward', { text: 'Backward', disabled: !canBackward }),
    command('Send to back', ChevronsDown, 'send-back', { text: 'Back', disabled: !canBack }),
  ];
  const align = ALIGN_BUTTONS.map(({ edge, Icon }) => command(ALIGN_LABELS[edge], Icon, ALIGN_ACTIONS[edge], { disabled: !canAlign }));
  const items: MoreItem[] = [
    ...(can('trim-video') ? [command('Trim video', Scissors, 'trim-video')] : []),
    ...(photo?.assetId ? [command('Clear photo', Eraser, 'clear-photo')] : []),
    command(allLocked ? 'Unlock' : 'Lock', allLocked ? LockOpen : Lock, 'toggle-lock'),
    command(allVisible ? 'Hide' : 'Show', allVisible ? EyeOff : Eye, 'toggle-visible'),
    ...(can('group') ? [command('Group', GroupIcon, 'group')] : []),
    ...(can('ungroup') ? [command('Ungroup', UngroupIcon, 'ungroup')] : []),
    ...(onLayers ? [{ label: 'Layers', Icon: Layers, onSelect: onLayers }] : []),
    command('Select all', Scan, 'select-all'),
  ];

  return (
    <div
      role="toolbar"
      aria-label="Selection actions"
      className="mobile-selbar relative z-30 shrink-0"
      style={{ paddingBottom: 'env(safe-area-inset-bottom)' }}
    >
      {moreOpen && <MoreSheet stack={stack} align={align} items={items} trigger={moreButton} onClose={closeMore} />}
      <div className="mobile-selbar-row flex h-16 items-stretch">
        <div role="status" aria-label={`Selected: ${label}`} className="mobile-selbar-chip flex shrink-0 flex-col items-center justify-center gap-1 border-r border-line">
          <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-accent-soft text-accent">
            <Icon size={15} strokeWidth={1.9} aria-hidden />
          </span>
          <span className="mobile-selbar-kind max-w-full truncate px-1 text-[11px] font-medium leading-none text-ink">{label}</span>
        </div>

        <div className="mobile-selbar-actions">
          {slots.map((slot) => <BarButton key={slot.label} {...slot} />)}
          <BarButton Icon={Trash2} label="Delete" tone="danger" disabled={!can('delete-layer')} onClick={() => run('delete-layer')} />
          <button
            ref={moreButton}
            type="button"
            aria-label={MORE_LABEL}
            aria-haspopup="menu"
            aria-expanded={moreOpen}
            className={`${barButton} ${moreOpen ? 'bg-bg-hover text-ink' : 'text-ink-dim active:text-ink'}`}
            onClick={() => {
              mobileHaptic('selection');
              if (moreOpen) closeMore(true); else setMoreFor(selectionKey);
            }}
          >
            <MoreHorizontal size={22} strokeWidth={1.8} aria-hidden />
            <span className="whitespace-nowrap">More</span>
          </button>
        </div>

        <div className="mobile-selbar-done flex shrink-0 items-center justify-center border-l border-line">
          <button
            type="button"
            aria-label="Done"
            className="group flex h-11 w-11 touch-manipulation select-none items-center justify-center"
            onClick={() => {
              mobileHaptic('selection');
              useEditorSession.getState().selectLayer(null);
            }}
          >
            <span className="flex h-9 w-9 items-center justify-center rounded-full bg-accent text-accent-ink transition-[background-color,scale] duration-150 group-active:scale-95 group-active:bg-accent-hover">
              <Check size={20} strokeWidth={2.5} aria-hidden />
            </span>
          </button>
        </div>
      </div>
    </div>
  );
}
