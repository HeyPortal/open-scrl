import { BufferTarget, CanvasSource, Mp4OutputFormat, Output } from 'mediabunny';
import { useAssets } from '../../src/store/assets';
import { useDocumentStore } from '../../src/editor/documentStore';

/** Frames hold one shade per second, so a screenshot or pixel says which second is showing. */
export const shadeOf = (second: number) => 20 + second * 18;

/** Imports a generated MP4 into the open project and adds it to the current slide. Null without an H.264 encoder. */
export async function addTrimVideo(seconds = 12, name = 'clip.mp4') {
  if (!('VideoEncoder' in window) || !(await VideoEncoder.isConfigSupported({ codec: 'avc1.64002a', width: 320, height: 240 })).supported) return null;
  const canvas = document.createElement('canvas');
  canvas.width = 320; canvas.height = 240;
  const ctx = canvas.getContext('2d')!;
  const target = new BufferTarget();
  const output = new Output({ format: new Mp4OutputFormat(), target });
  const source = new CanvasSource(canvas, { codec: 'avc', bitrate: 1_000_000, keyFrameInterval: 1 });
  output.addVideoTrack(source, { frameRate: 10 });
  await output.start();
  for (let index = 0; index < seconds * 10; index++) {
    const second = Math.floor(index / 10), shade = shadeOf(second);
    ctx.fillStyle = `rgb(${shade} ${shade} ${shade})`; ctx.fillRect(0, 0, 320, 240);
    ctx.fillStyle = '#ff5b8a'; ctx.font = 'bold 90px sans-serif'; ctx.textAlign = 'center'; ctx.fillText(String(second), 160, 220);
    await source.add(index / 10, 1 / 10);
  }
  source.close(); await output.finalize();
  await useAssets.getState().importFiles([new File([target.buffer!], name, { type: 'video/mp4' })]);
  const asset = useAssets.getState().assets.find((item) => item.name === name)!;
  useDocumentStore.getState().addImageLayer(asset.id, asset);
  return { layerId: useDocumentStore.getState().selectedLayerId!, duration: asset.duration };
}
