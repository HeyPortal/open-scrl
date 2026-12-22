import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Project Snapshot Decoding (shared by Export and Phone Preview)

/// Decodes a live document snapshot produced by Rust (`save::project_snapshot_json`) into a
/// native `Project` and a read-only `MediaStore` pointing directly at the media files on disk.
enum StudioProjectSnapshot {
    private struct Payload: Decodable {
        var project: ProjectFile
        var files: [String: String]
    }

    static func decode(_ data: Data) throws -> (Project, MediaStore) {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let project = try payload.project.makeProject()
        let media = MediaStore()
        for (id, path) in payload.files where !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                media.register(id, workingCopy: url)
            }
        }
        return (project, media)
    }
}

// MARK: - Slide Selection Range Parsing

enum ExportSlideSelection: String, CaseIterable, Identifiable {
    case all, current, custom
    var id: String { rawValue }
}

/// Parses a 1-based slide range specification like `"1-3, 5, 7-9"` into sorted unique 0-based
/// slide indices within `0..<count`. Returns `nil` when empty or malformed.
func parseSlideRange(_ text: String, count: Int) -> [Int]? {
    guard count > 0 else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var indices = Set<Int>()
    for rawPart in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
        let part = rawPart.trimmingCharacters(in: .whitespaces)
        guard !part.isEmpty else { return nil }
        let normalized = part.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        let bounds = normalized.split(separator: "-", omittingEmptySubsequences: false)
        if bounds.count == 1 {
            guard let n = Int(bounds[0].trimmingCharacters(in: .whitespaces)), (1...count).contains(n) else { return nil }
            indices.insert(n - 1)
        } else if bounds.count == 2 {
            guard let lo = Int(bounds[0].trimmingCharacters(in: .whitespaces)),
                  let hi = Int(bounds[1].trimmingCharacters(in: .whitespaces)),
                  lo <= hi, (1...count).contains(lo), (1...count).contains(hi) else { return nil }
            for n in lo...hi { indices.insert(n - 1) }
        } else {
            return nil
        }
    }
    return indices.isEmpty ? nil : indices.sorted()
}

// MARK: - Export Progress & Banner State

struct StudioExportState: Equatable {
    var title: String
    var detail: String
    var fraction: Double?
}

struct StudioExportNotice: Identifiable {
    let id = UUID()
    var message: String
    var isError = false
    var revealURL: URL?
}

@MainActor @Observable
final class StudioExportController {
    /// The editor whose project this exports.
    @ObservationIgnored private weak var model: StudioModel?

    init(_ model: StudioModel) { self.model = model }

    var state: StudioExportState?
    var notice: StudioExportNotice?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var lastHDRExportReport: HDRExportReport?

    var isExporting: Bool { state != nil }

    func cancel() {
        exportTask?.cancel()
    }

    func dismissNotice() {
        notice = nil
    }

    private var hdrSuffix: String {
        lastHDRExportReport.map { " " + $0.summary } ?? ""
    }

    private func runExport(
        _ title: String,
        notification: ExportCompletionNotification? = nil,
        work: @escaping (_ report: @escaping @Sendable (String, Double?) -> Void) async throws -> Void,
        completion: @escaping () -> Void
    ) {
        guard state == nil, exportTask == nil else { return }
        lastHDRExportReport = nil
        notice = nil
        state = StudioExportState(title: title, detail: "Preparing…", fraction: nil)
        let activity = ExportActivity.shared
        let job = activity.begin(window: model?.window, notification: notification)
        let report: @Sendable (String, Double?) -> Void = { [weak self] detail, fraction in
            Task { @MainActor in
                // A report still queued when its export ended mustn't touch the next one.
                guard let self, activity.contains(job) else { return }
                activity.update(job, fraction: fraction)
                self.state?.detail = detail
                self.state?.fraction = fraction
            }
        }
        exportTask = Task { [weak self] in
            let succeeded: Bool
            do {
                try await work(report)
                try Task.checkCancellation()
                succeeded = true
            } catch is CancellationError {
                succeeded = false
            } catch ExportError.cancelled {
                succeeded = false
            } catch {
                succeeded = false
                if !Task.isCancelled {
                    self?.notice = StudioExportNotice(message: error.localizedDescription, isError: true)
                }
            }
            activity.finish(job, succeeded: succeeded)
            self?.state = nil
            self?.exportTask = nil
            if succeeded { completion() }
        }
    }

    // MARK: Export Carousel Sheet

    func exportCarousel(snapshotData: Data, activeSlide: Int) {
        guard state == nil else { return }
        let decoded: (Project, MediaStore)
        do {
            decoded = try StudioProjectSnapshot.decode(snapshotData)
        } catch {
            notice = StudioExportNotice(message: "Cannot prepare export: \(error.localizedDescription)", isError: true)
            return
        }
        let (project, media) = decoded
        let count = project.slides.count
        guard count > 0 else { return }
        let clampedActive = max(0, min(activeSlide, count - 1))
        let base = CarouselExporter.safeFileName(project.name)

        let panel = NSSavePanel()
        panel.title = "Export Carousel"
        panel.prompt = "Export"
        panel.message = "Each slide becomes a numbered file in posting order. Slides with GIFs or videos export as MP4."
        panel.canCreateDirectories = true

        let model = StudioExportPanelModel(
            panel: panel,
            baseName: "\(base) Carousel",
            slideCount: count,
            activeSlide: clampedActive,
            project: project,
            media: media
        )
        let accessory = NSHostingView(rootView: StudioExportAccessoryView(model: model))
        accessory.sizingOptions = [.intrinsicContentSize]
        accessory.frame.size = accessory.fittingSize
        model.accessoryHost = accessory
        panel.accessoryView = accessory
        panel.isExtensionHidden = false
        model.apply()
        model.refreshHDRScan()

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else {
                model.cancelHDRScan()
                return
            }
            let selectedSlides = model.resolvedSlides ?? Array(0..<count)
            guard !selectedSlides.isEmpty else {
                model.cancelHDRScan()
                self.notice = StudioExportNotice(message: "Choose at least one valid slide to export.", isError: true)
                return
            }
            let options = ExportOptions.current
            let zip = Preferences.packaging == .zip
            let exportCount = selectedSlides.count
            let allSlides = selectedSlides == Array(0..<count)

            let animated = selectedSlides.contains { VideoSlideRenderer.isAnimated(project, slide: $0) }
            self.runExport("Exporting Carousel", notification: animated ? Self.finished("Carousel Exported", project, "\(exportCount) slide\(exportCount == 1 ? " is" : "s are") ready.") : nil) { report in
                if options.adaptiveHDR && options.supportsHDR,
                   selectedSlides.contains(where: { !VideoSlideRenderer.isAnimated(project, slide: $0) }) {
                    let hdrSlides = await CarouselExporter.hdrSlideIndices(project, media: media, slides: selectedSlides)
                    if hdrSlides.isEmpty {
                        throw HDRExportError.noHDRContent
                    }
                }

                let stageRoot = FileManager.default.temporaryDirectory
                    .appending(path: "OpenSCRL-Export-\(UUID().uuidString)")
                let folder = zip ? stageRoot.appending(path: "\(base) Carousel") : url
                defer {
                    if zip { try? FileManager.default.removeItem(at: stageRoot) }
                }

                if !zip {
                    try? FileManager.default.removeItem(at: url)
                }

                if allSlides {
                    _ = try await CarouselExporter.exportAll(
                        project,
                        media: media,
                        options: options,
                        into: folder,
                        hdrReport: { [weak self] result in
                            guard let self, options.adaptiveHDR && options.supportsHDR else { return }
                            await MainActor.run { self.lastHDRExportReport = result }
                        }
                    ) { slide, fraction, video in
                        let detail = video
                            ? "Slide \(slide + 1) of \(count) · video \(Int(fraction * 100))%"
                            : "Slide \(slide + 1) of \(count)"
                        report(detail, (Double(slide) + fraction) / Double(count))
                    }
                } else {
                    try await Self.exportSubset(
                        project,
                        slides: selectedSlides,
                        media: media,
                        options: options,
                        into: folder,
                        hdrReport: { [weak self] result in
                            guard let self, options.adaptiveHDR && options.supportsHDR else { return }
                            await MainActor.run { self.lastHDRExportReport = result }
                        }
                    ) { done, slide, fraction, video in
                        let detail = video
                            ? "Slide \(slide + 1) (\(done + 1) of \(exportCount)) · video \(Int(fraction * 100))%"
                            : "Slide \(slide + 1) (\(done + 1) of \(exportCount))"
                        report(detail, (Double(done) + fraction) / Double(exportCount))
                    }
                }

                if zip {
                    try Task.checkCancellation()
                    report("Packaging…", nil)
                    try CarouselExporter.zip(folder: folder, to: url)
                }
            } completion: { [weak self] in
                guard let self else { return }
                let label = exportCount == 1 ? "slide" : "slides"
                self.notice = StudioExportNotice(
                    message: "Exported \(exportCount) \(label).\(self.hdrSuffix)",
                    isError: false,
                    revealURL: url
                )
            }
        }

        if let window = self.model?.window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    private static func finished(_ title: String, _ project: Project, _ text: String) -> ExportCompletionNotification {
        ExportCompletionNotification(title: title, body: "\(project.name) · \(text)")
    }

    // MARK: Share

    /// Exports every slide to a temporary folder and opens the share menu for the files.
    func shareCarousel(snapshotData: Data) {
        guard state == nil else { return }
        let decoded: (Project, MediaStore)
        do {
            decoded = try StudioProjectSnapshot.decode(snapshotData)
        } catch {
            notice = StudioExportNotice(message: "Cannot prepare sharing: \(error.localizedDescription)", isError: true)
            return
        }
        let (project, media) = decoded
        let count = project.slides.count
        guard count > 0 else { return }
        let base = CarouselExporter.safeFileName(project.name)
        let options = ExportOptions.current
        let animated = project.slides.indices.contains { VideoSlideRenderer.isAnimated(project, slide: $0) }
        var files: [URL] = []
        runExport("Preparing to Share", notification: animated ? Self.finished("Ready to Share", project, "Your carousel is ready to share.") : nil) { report in
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "OpenSCRL-Share-\(UUID().uuidString)")
                .appending(path: "\(base) Carousel")
            files = try await CarouselExporter.exportAll(project, media: media, options: options, into: folder) { slide, fraction, video in
                let detail = video
                    ? "Slide \(slide + 1) of \(count) · video \(Int(fraction * 100))%"
                    : "Slide \(slide + 1) of \(count)"
                report(detail, (Double(slide) + fraction) / Double(count))
            }
        } completion: { [weak self] in
            guard !files.isEmpty, let model = self?.model else { return }
            let picker = NSSharingServicePicker(items: files)
            if let anchor = model.shareAnchor, anchor.window != nil {
                picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            } else if let view = model.window?.contentView {
                let top = view.bounds.maxY - view.safeAreaInsets.top
                picker.show(relativeTo: CGRect(x: view.bounds.maxX - 120, y: top, width: 1, height: 1), of: view, preferredEdge: .minY)
            }
        }
    }

    // MARK: Export Single Slide Sheet

    func exportSlide(snapshotData: Data, activeSlide: Int) {
        guard state == nil else { return }
        let decoded: (Project, MediaStore)
        do {
            decoded = try StudioProjectSnapshot.decode(snapshotData)
        } catch {
            notice = StudioExportNotice(message: "Cannot prepare export: \(error.localizedDescription)", isError: true)
            return
        }
        let (project, media) = decoded
        guard !project.slides.isEmpty else { return }
        let index = max(0, min(activeSlide, project.slides.count - 1))
        let base = CarouselExporter.safeFileName(project.name)
        let animated = VideoSlideRenderer.isAnimated(project, slide: index)

        let panel = NSSavePanel()
        panel.title = "Export Slide"
        panel.prompt = "Export"
        panel.message = animated
            ? "This slide has animated media. Export it as an MP4, or as a still image of the first frame."
            : ""
        panel.nameFieldStringValue = "\(base) – Slide \(index + 1)"
        panel.allowedContentTypes = (animated ? [UTType.mpeg4Movie] : []) + [.png, .jpeg, .heic]
        panel.showsContentTypes = true
        panel.currentContentType = animated ? .mpeg4Movie : UTType(Preferences.stillFormat.typeIdentifier)
        panel.canCreateDirectories = true

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            var options = ExportOptions.current
            let type = panel.currentContentType ?? .png
            if type.conforms(to: .jpeg) {
                options.stillFormat = .jpeg
            } else if type.conforms(to: .heic) {
                options.stillFormat = .heic
            } else {
                options.stillFormat = .png
            }
            let video = type.conforms(to: .mpeg4Movie)
            self.runExport("Exporting Slide \(index + 1)", notification: video ? Self.finished("Slide Exported", project, "Slide \(index + 1) is ready.") : nil) { report in
                let result = try await CarouselExporter.exportSlide(
                    project,
                    slide: index,
                    media: media,
                    options: options,
                    to: url,
                    allowVideo: video
                ) { fraction in
                    report(video ? "Rendering video · \(Int(fraction * 100))%" : "Rendering", fraction)
                }
                if options.adaptiveHDR && options.supportsHDR && !video {
                    await MainActor.run { self.lastHDRExportReport = result }
                }
            } completion: { [weak self] in
                guard let self else { return }
                self.notice = StudioExportNotice(
                    message: "Exported slide \(index + 1).\(self.hdrSuffix)",
                    isError: false,
                    revealURL: url
                )
            }
        }

        if let window = model?.window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    /// Exports a subset of slide indices while keeping the full `Project` intact so seam-spanning
    /// photos and blend partners across adjacent slides render identically.
    private static func exportSubset(
        _ project: Project,
        slides: [Int],
        media: MediaStore,
        options: ExportOptions,
        into folder: URL,
        hdrReport: @escaping @Sendable (HDRExportReport) async -> Void,
        progress: @escaping @Sendable (_ done: Int, _ slide: Int, _ fraction: Double, _ video: Bool) -> Void
    ) async throws {
        let images = ExportImageSource(media: media)
        await images.prepareMedia(for: project.usedAssets)
        let hdrImages = options.adaptiveHDR && options.supportsHDR ? HDRExportImageSource(media: media, sdr: images) : nil
        let sources = hdrImages.map { HDRStillExporter.sourceSlideIndices(project, slides: slides, images: $0) } ?? []
        if hdrImages != nil && sources.isEmpty && slides.contains(where: { !VideoSlideRenderer.isAnimated(project, slide: $0) }) {
            throw HDRExportError.noHDRContent
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var report = HDRExportReport(sourceSlideIndices: sources)
        for (pos, index) in slides.enumerated() {
            try Task.checkCancellation()
            let number = String(format: "%02d", index + 1)
            if VideoSlideRenderer.isAnimated(project, slide: index) {
                let url = folder.appending(path: "\(number).mp4")
                progress(pos, index, 0, true)
                try await VideoSlideRenderer.render(
                    project: project,
                    slide: index,
                    media: media,
                    scale: options.scale,
                    fps: options.frameRate,
                    to: url
                ) { fraction in
                    progress(pos, index, fraction, true)
                }
            } else {
                progress(pos, index, 0, false)
                let url = folder.appending(path: "\(number).\(options.stillFormat.fileExtension)")
                if try CarouselExporter.writeStill(
                    project,
                    slide: index,
                    images: images,
                    hdrImages: hdrImages,
                    options: options,
                    to: url
                ) {
                    report.hdrSlideIndices.append(index)
                }
                progress(pos, index, 1, false)
            }
        }
        await hdrReport(report)
    }
}

// MARK: - Save Panel Accessory Model & View

@MainActor
final class StudioExportPanelModel: ObservableObject {
    weak var panel: NSSavePanel?
    weak var accessoryHost: NSView?
    let baseName: String
    let slideCount: Int
    let activeSlide: Int
    let project: Project
    let media: MediaStore

    @Published var packaging = Preferences.packaging {
        didSet {
            UserDefaults.standard.set(packaging.rawValue, forKey: Preferences.Key.packaging)
            apply()
        }
    }
    @Published var slideSelection: ExportSlideSelection = .all {
        didSet {
            refreshHDRScan()
            resizeAccessory()
        }
    }
    @Published var rangeText: String
    /// Slides whose photos carry HDR highlights; nil while checking.
    @Published var hdrSlideCount: Int?

    private var hdrTask: Task<Void, Never>?

    init(panel: NSSavePanel, baseName: String, slideCount: Int, activeSlide: Int, project: Project, media: MediaStore) {
        self.panel = panel
        self.baseName = baseName
        self.slideCount = slideCount
        self.activeSlide = activeSlide
        self.project = project
        self.media = media
        self.rangeText = slideCount > 1 ? "1-\(slideCount)" : "1"
    }

    var resolvedSlides: [Int]? {
        switch slideSelection {
        case .all: Array(0..<slideCount)
        case .current: [activeSlide]
        case .custom: parseSlideRange(rangeText, count: slideCount)
        }
    }

    func apply() {
        guard let panel else { return }
        if packaging == .zip {
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = "\(baseName).zip"
        } else {
            panel.allowedContentTypes = []
            panel.nameFieldStringValue = baseName
        }
    }

    func resizeAccessory() {
        DispatchQueue.main.async { [weak self] in
            guard let host = self?.accessoryHost else { return }
            host.invalidateIntrinsicContentSize()
            host.frame.size = host.fittingSize
            self?.panel?.layoutIfNeeded()
        }
    }

    func refreshHDRScan() {
        hdrTask?.cancel()
        guard let slides = resolvedSlides, !slides.isEmpty else {
            hdrSlideCount = 0
            return
        }
        hdrSlideCount = nil
        let project = self.project
        let media = self.media
        hdrTask = Task { [weak self] in
            let found = await CarouselExporter.hdrSlideIndices(project, media: media, slides: slides)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.hdrSlideCount = found.count }
        }
    }

    func cancelHDRScan() {
        hdrTask?.cancel()
        hdrTask = nil
    }
}

private struct StudioExportAccessoryView: View {
    @ObservedObject var model: StudioExportPanelModel
    @AppStorage(Preferences.Key.stillFormat) private var stillFormat = Preferences.StillFormat.png.rawValue
    @AppStorage(Preferences.Key.jpegQuality) private var quality = 0.92
    @AppStorage(Preferences.Key.exportScale) private var scale = 1.0
    @AppStorage(Preferences.Key.videoFrameRate) private var frameRate = 30
    @AppStorage(Preferences.Key.adaptiveHDR) private var adaptiveHDR = false

    private var hdrNote: String {
        switch model.hdrSlideCount {
        case nil: return "Checking photos for HDR…"
        case 0?: return "No slides have HDR photos."
        case let count?: return "\(count) slide\(count == 1 ? " has" : "s have") HDR photos. Other slides export as standard images."
        }
    }

    private var rangeHint: (text: String, valid: Bool) {
        if let slides = parseSlideRange(model.rangeText, count: model.slideCount) {
            return ("\(slides.count) slide\(slides.count == 1 ? "" : "s") selected (1–\(model.slideCount)).", true)
        }
        return ("Enter slide numbers between 1 and \(model.slideCount), e.g. 1-3, 5.", false)
    }

    var body: some View {
        Form {
            Picker("Save as:", selection: $model.packaging) {
                ForEach(Preferences.Packaging.allCases) { Text($0.title).tag($0) }
            }
            if model.slideCount > 1 {
                Picker("Slides:", selection: $model.slideSelection) {
                    Text("All slides (\(model.slideCount))").tag(ExportSlideSelection.all)
                    Text("Current slide (Slide \(model.activeSlide + 1))").tag(ExportSlideSelection.current)
                    Text("Custom range…").tag(ExportSlideSelection.custom)
                }
                if model.slideSelection == .custom {
                    LabeledContent("Range:") {
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("1-\(model.slideCount)", text: $model.rangeText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 220)
                                .onChange(of: model.rangeText) { _, _ in model.refreshHDRScan() }
                            let hint = rangeHint
                            Text(hint.text)
                                .font(.caption)
                                .foregroundStyle(hint.valid ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: 220, alignment: .leading)
                    }
                }
            }
            Picker("Still slides:", selection: $stillFormat) {
                ForEach(Preferences.StillFormat.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: stillFormat) { _, _ in model.resizeAccessory() }
            if stillFormat != Preferences.StillFormat.png.rawValue {
                LabeledContent("Quality:") {
                    Slider(value: $quality, in: 0.5...1) { Text("Quality") } minimumValueLabel: { Text("Smaller") } maximumValueLabel: { Text("Best") }
                        .labelsHidden()
                        .frame(width: 220)
                }
                LabeledContent("HDR:") {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Keep HDR highlights", isOn: $adaptiveHDR)
                        Text(hdrNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 220, alignment: .leading)
                }
            }
            Picker("Resolution:", selection: $scale) {
                Text("1× (Instagram size)").tag(1.0)
                Text("2× (High detail)").tag(2.0)
            }
            Picker("Video frame rate:", selection: $frameRate) {
                Text("24 fps").tag(24)
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }
        }
        .formStyle(.columns)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .fixedSize()
    }
}

// MARK: - Export Progress Sheet

struct StudioExportProgressSheet: View {
    var controller: StudioExportController

    var body: some View {
        let state = controller.state ?? StudioExportState(title: "Exporting", detail: "", fraction: nil)
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.up.on.square")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tint)
            Text(state.title).font(.headline)
            Group {
                if let fraction = state.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .frame(width: 280)
            Text(state.detail)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) { controller.cancel() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .frame(width: 360)
    }
}

// MARK: - C FFI Entry Points

@MainActor @_cdecl("studio_export_carousel")
public func studioExportCarousel(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int, _ activeSlide: Int) {
    let data = Data(bytes: json, count: length)
    StudioModel.open[id]?.export.exportCarousel(snapshotData: data, activeSlide: activeSlide)
}

@MainActor @_cdecl("studio_share_carousel")
public func studioShareCarousel(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int) {
    StudioModel.open[id]?.export.shareCarousel(snapshotData: Data(bytes: json, count: length))
}

@MainActor @_cdecl("studio_export_slide")
public func studioExportSlide(_ id: UInt64, _ json: UnsafePointer<UInt8>, _ length: Int, _ activeSlide: Int) {
    let data = Data(bytes: json, count: length)
    StudioModel.open[id]?.export.exportSlide(snapshotData: data, activeSlide: activeSlide)
}

/// Programmatic export helper used by tests to exercise JPEG/HEIC/2x/range/ZIP through `CarouselExporter`.
@_cdecl("studio_export_test")
public func studioExportTest(
    _ json: UnsafePointer<UInt8>,
    _ length: Int,
    _ outPath: UnsafePointer<CChar>,
    _ format: UnsafePointer<CChar>,
    _ quality: Double,
    _ scale: Double,
    _ zip: Bool,
    _ range: UnsafePointer<CChar>
) -> Bool {
    let data = Data(bytes: json, count: length)
    let dest = URL(fileURLWithPath: String(cString: outPath))
    let stillFormat = Preferences.StillFormat(rawValue: String(cString: format)) ?? .png
    let rangeStr = String(cString: range)
    guard let (project, media) = try? StudioProjectSnapshot.decode(data) else { return false }
    let slides = rangeStr.isEmpty ? Array(project.slides.indices) : (parseSlideRange(rangeStr, count: project.slides.count) ?? [])
    guard !slides.isEmpty else { return false }
    let options = ExportOptions(stillFormat: stillFormat, jpegQuality: quality, scale: scale, frameRate: 30, adaptiveHDR: false)
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var ok = false
    Task.detached {
        do {
            let stage = FileManager.default.temporaryDirectory.appending(path: "OpenSCRL-TestExport-\(UUID().uuidString)")
            let folder = zip ? stage.appending(path: "Carousel") : dest
            defer { if zip { try? FileManager.default.removeItem(at: stage) } }
            if !zip { try? FileManager.default.removeItem(at: dest) }
            if slides == Array(project.slides.indices) {
                _ = try await CarouselExporter.exportAll(project, media: media, options: options, into: folder) { _, _, _ in }
            } else {
                let images = ExportImageSource(media: media)
                await images.prepareMedia(for: project.usedAssets)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for idx in slides {
                    let num = String(format: "%02d", idx + 1)
                    if VideoSlideRenderer.isAnimated(project, slide: idx) {
                        try await VideoSlideRenderer.render(project: project, slide: idx, media: media, scale: scale, fps: 30, to: folder.appending(path: "\(num).mp4")) { _ in }
                    } else {
                        try CarouselExporter.writeStill(project, slide: idx, images: images, hdrImages: nil, options: options, to: folder.appending(path: "\(num).\(stillFormat.fileExtension)"))
                    }
                }
            }
            if zip { try CarouselExporter.zip(folder: folder, to: dest) }
            ok = true
        } catch {
            NSLog("studio_export_test error: %@", String(describing: error))
        }
        sem.signal()
    }
    sem.wait()
    return ok
}
