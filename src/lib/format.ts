import type { Format } from '@/types';

// Instagram feed posts can be anything from 3:4 to 1.91:1, and a carousel uses one shape throughout.
// Projects save these names, so add sizes instead of renaming them. The Mac app lists the same ones in Project.swift.
export const FORMATS: Format[] = [
  { name: 'IG Portrait', width: 1080, height: 1350 },
  { name: 'IG Square', width: 1080, height: 1080 },
  { name: 'IG Portrait 3:4', width: 1080, height: 1440 },
  { name: 'IG Landscape 4:3', width: 1080, height: 810 },
  { name: 'IG Landscape 3:2', width: 1080, height: 720 },
  { name: 'IG Landscape 16:9', width: 1080, height: 608 },
  { name: 'IG Landscape', width: 1080, height: 566 },
  { name: 'IG Story / Reels', width: 1080, height: 1920 },
  { name: 'TikTok', width: 1080, height: 1920 },
  { name: 'Pinterest', width: 1000, height: 1500 },
];

export const DEFAULT_FORMAT = FORMATS[0];
