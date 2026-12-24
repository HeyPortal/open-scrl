// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { DEFAULT_EXPORT_SETTINGS } from '@/editor/exportStore';
import { deriveExportPlan } from './useExportPlan';

const portrait = { width: 1080, height: 1350 };
const hdrSupported = { hdr: true };
const hdrUnsupported = { hdr: false, error: 'WebGL2 required for HDR.' };

describe('deriveExportPlan', () => {
  it('computes carousel ZIP names, counts, and compact summary for stills', () => {
    const plan = deriveExportPlan({
      format: portrait,
      scope: 'all',
      indexes: [0, 1, 2],
      fileName: 'Trip / 2026',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'png', pixelRatio: 1 },
      animatedCount: 0,
      checking: false,
      capabilities: hdrSupported,
      report: null,
    });
    expect(plan.downloadName).toBe('Trip_2026_instagram.zip');
    expect(plan.action).toBe('Export carousel');
    expect(plan.kind).toBe('PNG');
    expect(plan.compactSummary).toBe('3 PNGs · 1080 × 1350 · ZIP');
    expect(plan.mobileHdrNote).toBeNull();
  });

  it('computes single-slide names, 2× dimensions, and JPEG summary', () => {
    const plan = deriveExportPlan({
      format: portrait,
      scope: 'current',
      indexes: [1],
      fileName: '  ',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'jpeg', pixelRatio: 2, quality: 0.85 },
      animatedCount: 0,
      checking: false,
      capabilities: hdrSupported,
      report: null,
    });
    expect(plan.downloadName).toBe('project_02.jpg');
    expect(plan.action).toBe('Save this slide');
    expect(plan.width).toBe(2160);
    expect(plan.height).toBe(2700);
    expect(plan.compactSummary).toBe('1 JPEG · 2160 × 2700');
  });

  it('locks image controls when all slides are animated MP4s and includes MP4 counts', () => {
    const allVideo = deriveExportPlan({
      format: portrait,
      scope: 'all',
      indexes: [0],
      fileName: 'Reel',
      settings: { ...DEFAULT_EXPORT_SETTINGS, animation: 'auto' },
      animatedCount: 1,
      checking: false,
      capabilities: hdrSupported,
      report: null,
    });
    expect(allVideo.imagesLocked).toBe(true);
    expect(allVideo.videoCount).toBe(1);
    expect(allVideo.stillCount).toBe(0);
    expect(allVideo.compactSummary).toBe('1 MP4 · 1080 × 1350 · ZIP');

    const mixed = deriveExportPlan({
      format: portrait,
      scope: 'chosen',
      indexes: [0, 1, 2],
      fileName: 'Reel',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'png', pixelRatio: 2, animation: 'auto' },
      animatedCount: 1,
      checking: false,
      capabilities: hdrSupported,
      report: null,
    });
    expect(mixed.action).toBe('Export selected slides');
    expect(mixed.imagesLocked).toBe(false);
    expect(mixed.compactSummary).toBe('2 PNGs + 1 MP4 · 2160 × 2700 · ZIP');
  });

  it('derives HDR notes, single-slide HDR still override, and mixed HDR report summary', () => {
    const hdrMulti = deriveExportPlan({
      format: portrait,
      scope: 'all',
      indexes: [0, 1, 2],
      fileName: 'Sun',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'hdr', animation: 'auto' },
      animatedCount: 1,
      checking: false,
      capabilities: hdrSupported,
      report: { hdrSlides: [0], sdrSlides: [1], videoSlides: [2] },
    });
    expect(hdrMulti.downloadName).toBe('Sun_HDR_instagram.zip');
    expect(hdrMulti.hdrSummary).toBe('HDR: slide 1 · Standard: slide 2 · MP4: slide 3');
    expect(hdrMulti.mobileHdrNote).toContain('gain map');
    expect(hdrMulti.compactSummary).toBe('2 HDR JPEGs + 1 MP4 · 1080 × 1350 · ZIP');

    const hdrSingle = deriveExportPlan({
      format: portrait,
      scope: 'current',
      indexes: [0],
      fileName: 'Sun',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'hdr', animation: 'auto' },
      animatedCount: 1,
      checking: false,
      capabilities: hdrSupported,
      report: { hdrSlides: [0], sdrSlides: [], videoSlides: [] },
    });
    expect(hdrSingle.stillsOnly).toBe(true);
    expect(hdrSingle.videoCount).toBe(0);
    expect(hdrSingle.downloadName).toBe('Sun_01_HDR.jpg');
    expect(hdrSingle.hdrSummary).toBe('');

    const unsupported = deriveExportPlan({
      format: portrait,
      scope: 'all',
      indexes: [0],
      fileName: 'Sun',
      settings: { ...DEFAULT_EXPORT_SETTINGS, format: 'png' },
      animatedCount: 0,
      checking: false,
      capabilities: hdrUnsupported,
      report: null,
    });
    expect(unsupported.mobileHdrNote).toBe('WebGL2 required for HDR.');
  });
});
