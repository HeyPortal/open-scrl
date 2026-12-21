import AppKit
import SwiftUI

// The sidebar's media library, after the original's `MediaPanel`. Sorting and filtering are the
// original's own code, and only change what is shown.

extension StudioState.MediaInfo {
    /// What sorting and filtering look at.
    fileprivate var asset: MediaAsset {
        MediaAsset(id: id, name: name, fileName: "", mime: mime, contentType: "", width: pixels.width, height: pixels.height,
                   size: bytes, hash: "", mediaKind: .image, duration: duration)
    }

    /// Videos show how long they are. Anything else that plays is an animated picture.
    fileprivate var length: String? {
        guard video else { return nil }
        if mime.hasPrefix("image/") || mime.contains("gif") { return "GIF" }
        let seconds = Int(duration.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// How many slides a panorama covers. Ordinary landscape photos are for one.
    fileprivate func span(in format: CanvasFormat) -> Int {
        let slides = pixels.width / max(1, pixels.height) / format.aspectRatio
        return slides >= 2.4 ? min(Int(slides.rounded()), 20) : 1
    }
}

/// The last order worked out for the library, as places in it.
struct MediaOrder {
    struct Key: Equatable {
        var assets: [MediaAsset]
        var sort: MediaSortOrder
        var orientations: Set<MediaOrientation>
    }
    var key: Key
    var places: [Int]
}

extension StudioModel {
    func sortedMedia(_ orientations: Set<MediaOrientation> = []) -> [StudioState.MediaInfo] {
        if mediaSort == .imported && orientations.isEmpty { return media }
        // Sorting names takes a while, so only when the order can be different.
        let key = MediaOrder.Key(assets: media.map(\.asset), sort: mediaSort, orientations: orientations)
        if order?.key != key {
            let places = Dictionary(media.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let shown = MediaLibraryOrder.displayed(key.assets, sort: mediaSort, orientations: orientations)
            order = MediaOrder(key: key, places: shown.compactMap { places[$0.id] })
        }
        return order?.places.map { media[$0] } ?? media
    }

    private func confirm(_ title: String, _ text: String, then remove: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let answered: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { remove() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: answered) } else { answered(alert.runModal()) }
    }

    /// Asks first when slides show the item.
    fileprivate func remove(_ item: StudioState.MediaInfo) {
        let remove = { self.send("removeMedia", ["media": item.id]) }
        guard item.used else { return remove() }
        confirm("Remove “\(item.name)” from this project?",
                "It has \(item.uses) use\(item.uses == 1 ? "" : "s") across photo layers and slide backgrounds. Photo layers will become empty slots; backgrounds will keep their fallback color.",
                then: remove)
    }

    fileprivate func removeUnused(_ copies: [StudioState.MediaInfo]) {
        confirm(copies.count == 1 ? "Remove 1 unused copy from this project?" : "Remove \(copies.count) unused copies from this project?",
                "These photos and videos were copied into the project by an earlier version of Open-SCRL and aren’t on any slide. Removing them takes them out of the media library and frees \(copies.storedSize) when the project is saved. You can’t undo this, and undo history is cleared. Files elsewhere on your Mac aren’t affected.") {
            self.send("removeUnused")
        }
    }
}

private extension [StudioState.MediaInfo] {
    var storedSize: String { ByteCountFormatter.string(fromByteCount: Int64(reduce(0) { $0 + $1.bytes }), countStyle: .file) }
}

struct StudioMediaSidebar: View {
    @Bindable var model: StudioModel
    @State private var isDropTargeted = false
    private let columns = [GridItem(.adaptive(minimum: 72, maximum: 120), spacing: 6)]

    var body: some View {
        let media = model.media
        let shown = model.sortedMedia(model.mediaOrientations)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Media").font(.headline)
                    Spacer()
                    if !media.isEmpty {
                        Text(shown.count == media.count ? "\(media.count)" : "\(shown.count) of \(media.count)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Button { model.send("import", [:]) } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .help("Import photos, GIFs, or videos")

                    StudioPhotosButton(model: model)
                }
                .controlSize(.large)

                Text("Or drop photos, GIFs, and videos here or onto the canvas. Media on your slides is saved in the project; the rest stays linked to the originals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                StudioStorageNotices(model: model)

                if media.isEmpty {
                    ContentUnavailableView {
                        Label("No Media Yet", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Import photos, GIFs, or videos to start filling your slides.")
                    } actions: {
                        Button("Open Project…") { model.send("open", [:]) }
                    }
                    .padding(.top, 20)
                } else {
                    StudioClickHint(model: model)
                    StudioMediaFilters(model: model)

                    if shown.isEmpty {
                        ContentUnavailableView {
                            Label("No Matching Media", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("No media matches the selected shapes.")
                        } actions: {
                            Button("Clear Filters") { model.mediaOrientations = [] }
                        }
                        .padding(.top, 8)
                    } else {
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(shown) { item in MediaTileView(item: item, model: model) }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.tint.opacity(0.08)))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).map(\.path)
            guard !paths.isEmpty else { return false }
            model.send("importLibrary", ["paths": paths])
            return true
        } isTargeted: { isDropTargeted = $0 }
    }
}

/// Media on slides that can't be saved with the project, and copies from older versions that
/// could be removed.
private struct StudioStorageNotices: View {
    var model: StudioModel

    var body: some View {
        let lost = model.media.filter { $0.used && $0.storage == "missing" }
        if !lost.isEmpty {
            notice("exclamationmark.triangle",
                   (lost.count == 1 ? "1 item on your slides isn’t saved in the project because its original can’t be read."
                       : "\(lost.count) items on your slides aren’t saved in the project because their originals can’t be read.")
                   + (lost.contains { $0.photo != nil } ? " Items from Photos need access to your Photos library." : " Right-click a missing item to locate it."))
        }
        let copies = model.media.filter { $0.copied && !$0.used }
        if !copies.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                notice("internaldrive",
                       copies.count == 1 ? "1 item that isn’t on a slide is stored in this project (\(copies.storedSize))."
                           : "\(copies.count) items that aren’t on a slide are stored in this project (\(copies.storedSize)).")
                Button("Remove Unused Copies…") { model.removeUnused(copies) }
                    .controlSize(.small)
            }
        }
    }

    private func notice(_ symbol: String, _ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
            Text(message).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.6)))
    }
}

/// What clicking a photo does now. Its own view, because it changes with the selection.
private struct StudioClickHint: View {
    var model: StudioModel

    var body: some View {
        let frame = model.frame
        Text(frame.map {
            $0.empty ? "Click a photo to fill “\($0.name)”."
                : "Click to replace the photo in “\($0.name)”, or click its current photo to duplicate it."
        } ?? "Click a photo to add it to the slide.")
            .font(.caption)
            .foregroundStyle(frame != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .padding(frame != nil ? 8 : 0)
            .background {
                if frame != nil { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.tint.opacity(0.12)) }
            }
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StudioMediaFilters: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Sort").font(.caption).foregroundStyle(.secondary)
                Picker("Sort Media", selection: $model.mediaSort) {
                    ForEach(MediaSortOrder.allCases) { order in Text(order.title).tag(order) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .help("Sort the media library. Your import order is kept.")
                .accessibilityLabel("Sort media")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(MediaOrientation.allCases) { orientation in
                    Toggle(isOn: shows(orientation)) {
                        Label(orientation.title, systemImage: orientation.symbol)
                            .labelStyle(.titleAndIcon)
                            .frame(maxWidth: .infinity)
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Show \(orientation.title.lowercased()) media. Combine shapes to show more; none shows all.")
                    .accessibilityLabel("\(orientation.title) media")
                }
                if !model.mediaOrientations.isEmpty {
                    Button("Clear filters") { model.mediaOrientations = [] }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Clear filters")
                        .accessibilityLabel("Clear media filters")
                }
            }
        }
    }

    private func shows(_ orientation: MediaOrientation) -> Binding<Bool> {
        Binding(
            get: { model.mediaOrientations.contains(orientation) },
            set: { if $0 { model.mediaOrientations.insert(orientation) } else { model.mediaOrientations.remove(orientation) } }
        )
    }
}

private struct MediaTileView: View {
    var item: StudioState.MediaInfo
    var model: StudioModel
    @State private var hovering = false

    @ViewBuilder private var picture: some View {
        if item.storage == "missing" {
            Image(systemName: "photo.badge.exclamationmark").font(.title2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        } else {
            MediaThumbView(path: item.path, video: item.video, photo: item.photo)
        }
    }

    @ViewBuilder private var kindBadge: some View {
        if let length = item.length {
            Label(length, systemImage: length == "GIF" ? "play.square.stack" : "video.fill")
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(4)
        }
    }

    @ViewBuilder private var usedBadge: some View {
        if item.used {
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .padding(4)
                .help("Used in this project")
        }
    }

    @ViewBuilder private var removeButton: some View {
        if hovering {
            Button { model.remove(item) } label: {
                Image(systemName: "trash").font(.system(size: 10, weight: .semibold)).padding(5)
                    .background(.black.opacity(0.6), in: Circle()).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(3)
            .help("Remove from Project")
        }
    }

    var body: some View {
        Button { model.send("place", ["media": item.id]) } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { picture }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay { MediaTileBorder(id: item.id, model: model, hovering: hovering) }
                .overlay(alignment: .bottomLeading) { kindBadge }
                .overlay(alignment: .topLeading) { usedBadge }
                .overlay(alignment: .topTrailing) { removeButton }
                .overlay(alignment: .bottomTrailing) { StudioStorageBadge(item: item) }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { MediaTileMenu(item: item, model: model) }
        .draggable(StudioMediaDragItem(assetID: item.id)) {
            MediaThumbView(path: item.path, video: item.video, photo: item.photo)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .help(item.size.count == 2 ? "\(item.name) · \(Int(item.size[0])) × \(Int(item.size[1]))" : item.name)
        .accessibilityLabel("\(item.name)\(item.video ? ", video" : "")\(item.used ? ", used" : "")")
    }
}

/// Marks the photo in the selected frame. Its own view, so selecting doesn't redraw every tile.
private struct MediaTileBorder: View {
    var id: String
    var model: StudioModel
    var hovering: Bool

    var body: some View {
        let current = model.frame?.asset == id
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(current ? AnyShapeStyle(.tint) : AnyShapeStyle(hovering ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08)),
                          lineWidth: current || hovering ? 2 : 1)
    }
}

private struct MediaTileMenu: View {
    var item: StudioState.MediaInfo
    var model: StudioModel

    var body: some View {
        let span = max(2, item.span(in: model.canvasFormat))
        Button("Add to Slide", systemImage: "plus.rectangle") { model.send("placeNew", ["media": item.id]) }
        Button("Spread Across \(span) Slides", systemImage: "rectangle.split.3x1") { model.send("spread", ["media": item.id, "span": span]) }
        if let frame = model.frame {
            Button(frame.empty ? "Fill “\(frame.name)”" : "Replace Photo in “\(frame.name)”", systemImage: "photo.badge.arrow.down") {
                model.send("placeIn", ["media": item.id, "layer": frame.id])
            }
        }
        StudioOriginalMenu(item: item, model: model)
        Divider()
        Button("Remove from Project", systemImage: "trash", role: .destructive) { model.remove(item) }
    }
}
