import { createContext, useContext } from 'react';

/** Categories of the touch inspector. Which ones a selection offers is in `TOUCH_TABS`. */
export type TouchTab = 'crop' | 'shape' | 'text' | 'color' | 'style' | 'arrange' | 'effects' | 'layout';

/** What the inspector is showing, which decides its categories. */
export type TouchSubject = 'image' | 'text' | 'shape' | 'multiple';

export const TOUCH_TABS: Record<TouchSubject, { id: TouchTab; label: string }[]> = {
  image: [{ id: 'crop', label: 'Crop' }, { id: 'shape', label: 'Shape' }, { id: 'effects', label: 'Effects' }, { id: 'layout', label: 'Layout' }],
  text: [{ id: 'text', label: 'Text' }, { id: 'color', label: 'Color' }, { id: 'effects', label: 'Effects' }, { id: 'layout', label: 'Layout' }],
  shape: [{ id: 'style', label: 'Style' }, { id: 'effects', label: 'Effects' }, { id: 'layout', label: 'Layout' }],
  multiple: [{ id: 'arrange', label: 'Arrange' }, { id: 'layout', label: 'Layout' }],
};

/**
 * Set by the mobile inspector sheet. When the context is `null` (desktop) the inspector renders
 * exactly as before; when present, the shared controls swap desktop-only affordances (the side
 * panel's Media tab, drag-to-adjust labels, keyboard hints) for touch-friendly ones.
 */
export interface TouchInspectorHost {
  /** Opens the mobile photo picker for the selected frame. Omit to hide the Replace link. */
  onReplacePhoto?: () => void;
  /** Opens the grid picker from a slide that has no grid. */
  onChooseGrid?: () => void;
  /** The category on screen. Omit to show every section, as the desktop does. */
  tab?: TouchTab;
}

export const TouchInspectorContext = createContext<TouchInspectorHost | null>(null);

export const useTouchInspector = () => useContext(TouchInspectorContext);

/** Returns whether a category's sections are on screen: always on desktop, only the open tab's on a phone. */
export function useTouchSections() {
  const tab = useTouchInspector()?.tab;
  return (...tabs: TouchTab[]) => !tab || tabs.includes(tab);
}
