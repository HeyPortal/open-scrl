# Web export

Click **Export** in the desktop toolbar, or tap it in the phone top bar.
Desktop also supports **Ctrl/Cmd + Shift + E**. The dialog and phone sheet
share the same settings. All rendering and packaging happen on your device.

![Desktop export settings](./images/web-export.webp)

- **All slides** downloads a ZIP in posting order. **This slide** downloads
  the selected slide directly. **Choose slides** lets you tap slides in the
  panorama to include or skip them; the ZIP keeps their original numbers
  (`01`, `03`, etc.).
- **PNG** preserves transparency. **JPEG** fills transparent areas white
  and lets you set quality from 50% to 100% (92% by default).
- **Size** is **1×** the canvas size or **2×** for more pixels.
  An IG Portrait image becomes 1080 × 1350 or 2160 × 2700 pixels. This
  changes the exported file, without changing the project or photo source.
- **Animations** appears when a selected slide contains a GIF or video.
  Choose **MP4** to keep them moving, or **Still** to export still frames in the chosen image format.
  MP4 stays at the original canvas dimensions. Every frame is rendered at
  its exact time, so slower phones take longer to export but don't drop or
  repeat frames. Browser WebCodecs/H.264 support is required for MP4; a
  hardware encoder is used when available, otherwise the browser's software
  encoder. If neither is available, choose still frames.
  A slide lasts as long as its longest clip, from 3 to 60 seconds; shorter
  clips repeat. [Trim a video](#trimming-a-video) to choose what plays.
- **File name** renames the download. ZIPs use
  `<name>_instagram.zip`; individual files use `<name>_01.png`, `.jpg`, or
  `.mp4`. Spaces and punctuation become underscores.

## Trimming a video

Select a video and choose **Trim video…** in its toolbar, right-click menu,
the **Clip** section of Properties, or the command palette. On a phone it's
under **More**, and in the **Crop** tab of **Edit**.

![The Trim video window with a clip marked on the timeline](./images/web-trim.webp)

- Drag either handle to change where the clip starts or ends. The preview
  shows the frame at that point.
- Drag the middle to slide the clip along the video without changing its length.
- Type exact times in **Start**, **End**, and **Length** (`12`, `0:12.5`), or
  focus a handle and use the arrow keys: 0.1 seconds a press, 1 second with Shift.

**Done** applies the trim as one undoable change. The original video isn't cut,
so **Use full video** always brings the rest back. The trim belongs to the layer:
the same video can play different parts on different slides. The canvas, slide
thumbnails, and MP4 export all use it.

## Preview and progress

The whole carousel appears at the top as one continuous panorama, so
photos spread across slides read across the seams. Slides left out of the
export are dimmed. Browsing or choosing slides there never changes the
editor selection. PNG previews show transparency as a checkerboard; JPEG
previews use white. Animations show a still preview.

The summary shows file count, dimensions, and the download name. Image
format, quality, resolution, and animation preferences last for the current
app session. The timeline's **Slide PNG** button remains a quick PNG export
at the original canvas size.

Progress appears during rendering and packaging. **Cancel export** stops
work before a download is issued and releases its resources. Once the browser
has received a download, manage it through the browser. A failed export
shows its error and can be retried. Closing the settings while an export runs
keeps it running; reopen Export to see progress or cancel.

Files download through the browser rather than going directly to Photos.
For the phone layout, see [mobile controls](./mobile.md#export-and-phone-preview).
