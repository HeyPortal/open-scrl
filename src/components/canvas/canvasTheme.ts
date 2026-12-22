export interface CanvasTheme {
  selection: string;
  selectionFill: string;
  dropFill: string;
  slideDropFill: string;
  slideOutline: string;
  slideShadow: string;
  transformerAnchorFill: string;
  guide: string;
  /** Equal-spacing markers and their label ink. */
  gap: string;
  gapInk: string;
  seam: string;
  workspace: string;
  inkDim: string;
  placeholder: { fill: string; selectedFill: string; stroke: string; icon: string; selectedIcon: string; label: string; selectedLabel: string };
}

/**
 * Keep the Konva palette aligned with styles/studio/tokens.css. Selection uses --c-accent-strong, which shows up
 * on white slides and on the dark stage; guides and gap markers use the brand coral and sun so they never read as
 * part of the selection.
 */
export const canvasTheme: CanvasTheme = {
  selection: '#0ea597', selectionFill: 'rgba(14,165,151,0.14)', dropFill: 'rgba(14,165,151,0.28)', slideDropFill: 'rgba(14,165,151,0.08)',
  slideOutline: '#2c2c33', slideShadow: '#000000', transformerAnchorFill: '#ffffff', guide: '#ff8064', gap: '#ffc65c', gapInk: '#3a2408', seam: '#f4f4f6', workspace: '#0a0a0c', inkDim: '#a1a1ad',
  placeholder: { fill: '#232329', selectedFill: '#17302f', stroke: '#34343c', icon: '#6b6b78', selectedIcon: '#4fd6c4', label: '#a1a1ad', selectedLabel: '#74e6d6' },
};
