import type { ProjectDocumentV2 } from '@/types';
import { createNamedBlobZip, downloadBlob, renderProjectSlides, zipBlobs } from '@/export/ExportController';
import { inspectSlideVideo, renderSlideAsVideoResource } from '@/export/video';

export interface ExportOptions { format:'png'|'jpeg'|'hdr';quality:number;pixelRatio:number;signal?:AbortSignal;animation?:'auto'|'still';fileName?:string;slideIndexes?:number[] }
export interface HDRExportReport { hdrSlides:number[];sdrSlides:number[];videoSlides:number[] }
export interface CarouselExportResult { files:File[];hdrReport:HDRExportReport|null }
export type ExportReporter = (label:string,fraction?:number)=>void;
const assertActive=(signal?:AbortSignal)=>{if(signal?.aborted)throw new DOMException('Export cancelled.','AbortError');};
const safeName=(doc:ProjectDocumentV2,options:Partial<ExportOptions>)=>(options.fileName??doc.name).trim().replace(/[^a-z0-9-_]+/gi,'_')||'project';
const stillOptions=(options:Partial<ExportOptions>)=>({format:options.format==='jpeg'?'jpeg' as const:'png' as const,quality:options.quality??.95,pixelRatio:options.pixelRatio??1,signal:options.signal});
export async function renderSlideToBlob(doc:ProjectDocumentV2,slideIndex:number,options:Partial<ExportOptions>={}){return (await renderProjectSlides(doc,[slideIndex],stillOptions(options)))[0];}
export async function exportSlide(doc:ProjectDocumentV2,slideIndex:number,options:Partial<ExportOptions>={},onProgress?:ExportReporter):Promise<File[]>{
  assertActive(options.signal);
  const slideId=doc.slideOrder[slideIndex];if(!slideId)throw new Error('The selected slide no longer exists.');
  const number=String(slideIndex+1).padStart(2,'0');
  if(options.format==='hdr'){
    onProgress?.(`Rendering HDR slide ${slideIndex+1}…`,0);
    const {renderHDRSlide}=await import('@/export/hdr');
    const blob=await renderHDRSlide(doc,slideIndex,options.pixelRatio===2?2:1,options.signal,{quality:options.quality??.95});assertActive(options.signal);
    const filename=`${safeName(doc,options)}_${number}_HDR.jpg`;
    downloadBlob(blob,filename);
    return [new File([blob],filename,{type:blob.type||'image/jpeg'})];
  }
  if(options.animation==='auto'&&(await inspectSlideVideo(doc,slideId)).animated){
    const video=await renderSlideAsVideoResource(doc,slideId,(frame,total)=>onProgress?.(`Rendering video · ${Math.round(frame/total*100)}%`,frame/total),{signal:options.signal});
    try{assertActive(options.signal);downloadBlob(video.blob,`${safeName(doc,options)}_${number}.mp4`,video.release);return [];}catch(error){await video.release();throw error;}
  }else{
    onProgress?.(`Rendering slide ${slideIndex+1}…`,0);
    const blob=await renderSlideToBlob(doc,slideIndex,options);assertActive(options.signal);if(!blob)throw new Error('The slide could not be rendered.');
    const ext=options.format==='jpeg'?'jpg':'png';
    const filename=`${safeName(doc,options)}_${number}.${ext}`;
    downloadBlob(blob,filename);
    return [new File([blob],filename,{type:blob.type||(ext==='jpg'?'image/jpeg':'image/png')})];
  }
}
export async function exportAllAsZip(doc:ProjectDocumentV2,options:Partial<ExportOptions>={},onProgress?:(i:number,total:number)=>void){const indexes=doc.slideOrder.map((_,i)=>i);const blobs=await renderProjectSlides(doc,indexes,{...stillOptions(options),onProgress:(p)=>{if(p.phase==='render')onProgress?.(p.current,p.total);}});const ext=options.format==='jpeg'?'jpg':'png';const zip=await zipBlobs(blobs,ext);const safe=doc.name.replace(/[^a-z0-9-_]+/gi,'_')||'project';downloadBlob(zip,`${safe}.zip`);}

export async function exportInstagramCarousel(doc:ProjectDocumentV2,onProgress?:ExportReporter,options:Partial<ExportOptions>={}):Promise<CarouselExportResult>{
  assertActive(options.signal);
  const indexes=options.slideIndexes??doc.slideOrder.map((_,index)=>index);
  if(indexes.length===0||indexes.some(index=>!Number.isInteger(index)||!doc.slideOrder[index]))throw new Error('Choose at least one valid slide to export.');
  const ordered=[...new Set(indexes)].sort((a,b)=>a-b);
  const isHdr=options.format==='hdr';
  const plan=await Promise.all(ordered.map(async(index)=>{const slideId=doc.slideOrder[index];const animated=isHdr||options.animation!=='still'?(await inspectSlideVideo(doc,slideId)).animated:false;return{slideId,index,animated,video:options.animation!=='still'&&animated};}));
  assertActive(options.signal);
  const hdr=isHdr?await import('@/export/hdr'):null;
  const heifSession=hdr?hdr.createHeifSession():null;
  const hdrReport:HDRExportReport|null=isHdr?{hdrSlides:[],sdrSlides:[],videoSlides:[]}:null;
  const quality=options.quality??.95;
  const pixelRatio:1|2=options.pixelRatio===2?2:1;
  const archive=await createNamedBlobZip();
  const safe=safeName(doc,options);
  const files:File[]=[];
  let hasVideo=false;
  const addSdrFallback=async(itemIndex:number,number:string,base?:Blob)=>{
    const blob=base??(await renderProjectSlides(doc,[itemIndex],{format:'jpeg',quality,pixelRatio,signal:options.signal}))[0];
    assertActive(options.signal);if(!blob)throw new Error(`Slide ${itemIndex+1} could not be rendered.`);
    await archive.add(`${number}.jpg`,blob);
    files.push(new File([blob],`${safe}_${number}.jpg`,{type:blob.type||'image/jpeg'}));
    hdrReport!.sdrSlides.push(itemIndex);
  };
  try{
    for(const [position,item] of plan.entries()){
      assertActive(options.signal);
      const number=String(item.index+1).padStart(2,'0');
      if(item.video){
        hasVideo=true;
        onProgress?.(`Slide ${position+1}/${plan.length} · video`,position/plan.length);
        const video=await renderSlideAsVideoResource(doc,item.slideId,(frame,total)=>onProgress?.(`Slide ${position+1}/${plan.length} · ${Math.round(frame/total*100)}%`,(position+frame/total)/plan.length),{signal:options.signal});
        try{await archive.add(`${number}.mp4`,video.blob);}finally{await video.release();}
        hdrReport?.videoSlides.push(item.index);
      }else if(hdr){
        if(item.animated){
          onProgress?.(`Slide ${position+1}/${plan.length} · image`,position/plan.length);
          await addSdrFallback(item.index,number);
        }else{
          onProgress?.(`Slide ${position+1}/${plan.length} · HDR`,position/plan.length);
          try{
            const blob=await hdr.renderHDRSlide(doc,item.index,pixelRatio,options.signal,{quality,heifSession:heifSession!});
            assertActive(options.signal);
            await archive.add(`${number}_HDR.jpg`,blob);
            files.push(new File([blob],`${safe}_${number}_HDR.jpg`,{type:blob.type||'image/jpeg'}));
            hdrReport!.hdrSlides.push(item.index);
          }catch(error){
            if(error instanceof hdr.NoVisibleHDRError){await addSdrFallback(item.index,number,error.base);}
            else throw error;
          }
        }
      }else{
        onProgress?.(`Slide ${position+1}/${plan.length} · image`,position/plan.length);
        const [blob]=await renderProjectSlides(doc,[item.index],stillOptions(options));
        assertActive(options.signal);if(!blob)throw new Error(`Slide ${item.index+1} could not be rendered.`);
        const ext=options.format==='jpeg'?'jpg':'png';
        await archive.add(`${number}.${ext}`,blob);
        files.push(new File([blob],`${safe}_${number}.${ext}`,{type:blob.type||(ext==='jpg'?'image/jpeg':'image/png')}));
      }
    }
    if(isHdr&&hdrReport!.hdrSlides.length===0)throw new hdr!.NoVisibleHDRError('No selected slides have visible HDR highlights. No SDR substitution was made.');
    assertActive(options.signal);onProgress?.('Packaging…',1);
    const zip=await archive.close();
    try{assertActive(options.signal);downloadBlob(zip.blob,`${safe}${isHdr?'_HDR':''}_instagram.zip`,zip.release);return{files:hasVideo?[]:files,hdrReport};}catch(error){await zip.release();throw error;}
  }catch(error){
    await archive.discard();
    throw error;
  }finally{
    heifSession?.dispose();
  }
}
