import AVFoundation
import SwiftUI

/// Picks the part of a video that plays. The file itself is never cut, so the rest can be
/// brought back at any time.
struct TrimSheet: View {
    var controller: EditorController
    var layer: Layer
    @State private var session: TrimSession
    @FocusState private var focusedHandle: ClipRange.Edge?

    init(controller: EditorController, layer: Layer, asset: MediaAsset) {
        self.controller = controller
        self.layer = layer
        _session = State(initialValue: TrimSession(asset: asset, trim: layer.image?.trim, media: controller.document.media))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Trim Video").font(.title3.weight(.semibold))
                Text(session.asset.name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            stage
            HStack(spacing: 10) {
                Button(session.isPlaying ? "Pause" : "Play Clip", systemImage: session.isPlaying ? "pause.fill" : "play.fill") { session.togglePlayback() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 28, height: TrimTimeline.height)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .help(session.isPlaying ? "Pause (Space)" : "Play Clip (Space)")
                TrimTimeline(session: session, focusedHandle: $focusedHandle)
            }
            .disabled(!session.isReady)
            HStack(spacing: 14) {
                TrimTimeField(title: "Start", field: .start, session: session)
                TrimTimeField(title: "End", field: .end, session: session)
                TrimTimeField(title: "Length", field: .length, session: session)
                Spacer(minLength: 0)
                Text("\(ClipRange.format(session.playhead - session.range.start)) / \(ClipRange.format(session.range.length))")
                    .monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .disabled(!session.isReady)
            Text(session.isReady ? exportHint : " ")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            HStack {
                Button("Use Full Video") { session.useFullVideo() }
                    .disabled(!session.isReady || session.trim == nil)
                Spacer()
                Button("Cancel", role: .cancel) { controller.trimmingLayerID = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    // Return can arrive while a time is still being typed.
                    session.commitText()
                    controller.trimVideo(layer.id, session.trim)
                    controller.trimmingLayerID = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!session.isReady)
            }
        }
        .padding(22)
        .frame(width: 660)
        .defaultFocus($focusedHandle, .both)
        .onKeyPress(.space) { session.togglePlayback(); return .handled }
        .task { await session.load() }
        .onDisappear { session.stop() }
    }

    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black)
            if let message = session.error {
                ContentUnavailableView(message, systemImage: "video.slash").foregroundStyle(.white)
            } else {
                PlayerLayerView(player: session.player)
                    .contentShape(Rectangle())
                    .onTapGesture { session.togglePlayback() }
                    .accessibilityLabel("Clip preview")
                if !session.isReady { ProgressView().controlSize(.small) }
            }
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var exportHint: String {
        var draft = controller.project
        guard let slide = draft.locate(layer: layer.id)?.slide else { return " " }
        let trim = session.trim
        draft.updateLayer(layer.id) { $0.image?.trim = trim }
        let length = session.range.length, total = VideoSlideRenderer.duration(of: draft, slide: slide)
        if length > VideoSlideRenderer.maxDuration {
            return "Slides export up to \(Int(VideoSlideRenderer.maxDuration)) seconds, so the end of this clip will be cut off."
        }
        let exports = "The slide exports as a \(total.formatted(.number.precision(.fractionLength(0...1))))-second video"
        if total - length < 0.05 { return "\(exports). The original file isn’t changed." }
        return total <= VideoSlideRenderer.defaultDuration
            ? "\(exports), the shortest allowed, so this clip repeats to fill it."
            : "\(exports) because another clip on it is longer. This one repeats to fill it."
    }
}

/// The trimmer's player and draft range. Nothing reaches the project until Done.
@MainActor @Observable
final class TrimSession {
    enum Field: Hashable { case start, end, length }

    let asset: MediaAsset
    let player = AVPlayer()
    private(set) var range: ClipRange
    private(set) var duration = 0.0
    private(set) var playhead = 0.0
    private(set) var isPlaying = false
    private(set) var frames: [CGImage?] = []
    private(set) var error: String?
    /// A time being typed, applied on Return, Tab or Done.
    private var typed: (field: Field, text: String)?

    var isReady: Bool { duration > 0 && error == nil }
    var trim: VideoTrim? { range.trim(of: duration) }

    @ObservationIgnored private let media: MediaStore
    @ObservationIgnored private let savedTrim: VideoTrim?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var filmstrip: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var seeking = false
    /// Only the newest target waits: seeking again before a seek lands would stall the picture.
    @ObservationIgnored private var pendingSeek: Double?
    /// The out point is the first moment not shown, so its preview steps back to the last that is.
    private static let lastFrame = 0.04
    static let filmstripCount = 12

    init(asset: MediaAsset, trim: VideoTrim?, media: MediaStore) {
        self.asset = asset
        self.media = media
        savedTrim = trim
        range = ClipRange(trim, duration: asset.duration)
    }

    func load() async {
        await media.prepare(asset)
        guard !stopped else { return }
        guard let url = media.fileURL(for: asset) else { error = "This video is missing."; return }
        let movie = AVURLAsset(url: url)
        let seconds = (try? await movie.load(.duration).seconds) ?? 0
        guard !stopped else { return }
        guard seconds.isFinite, seconds > 0 else { error = "This video can’t be read."; return }
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        let item = AVPlayerItem(asset: movie)
        player.replaceCurrentItem(with: item)
        // Seeking raises an exception until the item is ready.
        let isPlayable = await Self.becomesReady(item)
        guard !stopped else { return }
        guard isPlayable else { error = "This video can’t be played."; return }
        duration = seconds
        range = ClipRange(savedTrim, duration: seconds)
        updateEnd()
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restart()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.advance(to: time.seconds)
            }
        }
        seek(to: range.start)
        loadFilmstrip(movie)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { play() }
    }

    /// Combine's `publisher(for: \.status).values` misses this change, so it's observed directly.
    private static func becomesReady(_ item: AVPlayerItem) async -> Bool {
        let statuses = AsyncStream<AVPlayerItem.Status> { continuation in
            let observation = item.observe(\.status, options: [.initial, .new]) { item, _ in continuation.yield(item.status) }
            continuation.onTermination = { _ in observation.invalidate() }
        }
        for await status in statuses where status != .unknown { return status == .readyToPlay }
        return false
    }

    func stop() {
        stopped = true
        filmstrip?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player.replaceCurrentItem(with: nil)
    }

    private func loadFilmstrip(_ movie: AVURLAsset) {
        let count = Self.filmstripCount, duration = duration
        frames = Array(repeating: nil, count: count)
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        // A nearby frame is close enough for a thumbnail, and much quicker to find.
        let tolerance = CMTime(seconds: duration / Double(count) / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        filmstrip = Task { [weak self] in
            for index in 0..<count {
                let time = CMTime(seconds: (Double(index) + 0.5) / Double(count) * duration, preferredTimescale: 600)
                let image = try? await generator.image(at: time).image
                guard !Task.isCancelled, let self else { return }
                self.frames[index] = image
            }
        }
    }

    // MARK: Playback

    func togglePlayback() {
        guard isReady else { return }
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard isReady, !stopped else { return }
        if playhead < range.start || playhead > range.end - 0.05 { seek(to: range.start) }
        isPlaying = true
        player.play()
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    private func restart() {
        guard isPlaying else { return }
        seek(to: range.start)
        player.play()
    }

    private func advance(to time: Double) {
        guard !seeking, time.isFinite else { return }
        playhead = min(range.end, max(range.start, time))
        if isPlaying, time > range.end + 0.05 || time < range.start - 0.05 { restart() }
    }

    func seek(to time: Double) {
        playhead = min(range.end, max(range.start, time))
        guard !seeking else { pendingSeek = time; return }
        seeking = true
        Task {
            _ = await player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            seeking = false
            if let next = pendingSeek { pendingSeek = nil; seek(to: next) }
        }
    }

    private func updateEnd() {
        player.currentItem?.forwardPlaybackEndTime = range.end < duration - 0.001 ? CMTime(seconds: range.end, preferredTimescale: 600) : .invalid
    }

    // MARK: Editing

    /// Moves an end of the clip, or all of it, and shows the frame there.
    func move(_ edge: ClipRange.Edge, to time: Double, from base: ClipRange? = nil) {
        guard isReady else { return }
        pause()
        range = (base ?? range).moving(edge, to: time, duration: duration)
        updateEnd()
        seek(to: edge == .end ? max(range.start, range.end - Self.lastFrame) : range.start)
    }

    func useFullVideo() {
        typed = nil
        range = ClipRange(nil, duration: duration)
        updateEnd()
        seek(to: 0)
    }

    func value(_ field: Field) -> Double {
        switch field {
        case .start: range.start
        case .end: range.end
        case .length: range.length
        }
    }

    func text(_ field: Field) -> String {
        if let typed, typed.field == field { return typed.text }
        return ClipRange.format(value(field))
    }

    func type(_ text: String, in field: Field) {
        if typed?.field == field || text != ClipRange.format(value(field)) { typed = (field, text) }
    }

    /// Applies a typed time. Anything that isn't a time goes back to the current one.
    func commitText(_ field: Field? = nil) {
        guard let typed, field == nil || typed.field == field else { return }
        self.typed = nil
        guard let seconds = ClipRange.parse(typed.text), ClipRange.format(seconds) != ClipRange.format(value(typed.field)) else { return }
        switch typed.field {
        case .start: move(.start, to: seconds)
        case .end: move(.end, to: seconds)
        case .length: move(.end, to: range.start + seconds)
        }
    }
}

/// Frames of the whole video with a movable window over the part that plays.
private struct TrimTimeline: View {
    static let height: CGFloat = 56
    private static let handleWidth: CGFloat = 14
    private static let space = "trim-timeline"

    var session: TrimSession
    var focusedHandle: FocusState<ClipRange.Edge?>.Binding
    /// The range when the current drag began, and whether to resume playing after it.
    @State private var drag: (range: ClipRange, resume: Bool)?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - Self.handleWidth * 2)
            let scale = session.duration > 0 ? width / session.duration : 0
            let start = session.range.start * scale
            let end = session.duration > 0 ? session.range.end * scale : width
            ZStack(alignment: .topLeading) {
                filmstrip(width: width).offset(x: Self.handleWidth)
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, start)).offset(x: Self.handleWidth)
                Rectangle().fill(.black.opacity(0.6)).frame(width: max(0, width - end)).offset(x: Self.handleWidth + end)
                // Handles sit outside the clip, so they stay apart however short it gets.
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .frame(width: max(1, end - start))
                    .overlay { Rectangle().strokeBorder(.yellow, lineWidth: 3).padding(.horizontal, -3) }
                    .modifier(handle(.both, label: "Clip Position", scale: scale))
                    .offset(x: Self.handleWidth + start)
                Rectangle().fill(.white).frame(width: 2).shadow(radius: 1)
                    .offset(x: Self.handleWidth + session.playhead * scale - 1)
                    .allowsHitTesting(false)
                grip(symbol: "chevron.compact.left", corners: .init(topLeading: 7, bottomLeading: 7))
                    .modifier(handle(.start, label: "Clip Start", scale: scale))
                    .offset(x: start)
                grip(symbol: "chevron.compact.right", corners: .init(bottomTrailing: 7, topTrailing: 7))
                    .modifier(handle(.end, label: "Clip End", scale: scale))
                    .offset(x: Self.handleWidth + end)
            }
            .coordinateSpace(.named(Self.space))
        }
        .frame(height: Self.height)
        // The timeline is a map of the file, so it runs the same way in every language.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func filmstrip(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(session.frames.enumerated()), id: \.offset) { _, image in
                Rectangle().fill(.quaternary)
                    .overlay {
                        if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    }
                    .clipped()
            }
        }
        .frame(width: width, height: Self.height)
        .background(.quaternary)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func grip(symbol: String, corners: RectangleCornerRadii) -> some View {
        UnevenRoundedRectangle(cornerRadii: corners, style: .continuous)
            .fill(.yellow)
            .overlay { Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(.black) }
            .frame(width: Self.handleWidth)
            .contentShape(Rectangle())
    }

    private func handle(_ edge: ClipRange.Edge, label: String, scale: CGFloat) -> TrimHandle {
        TrimHandle(session: session, edge: edge, label: label, focusedHandle: focusedHandle,
                   onDrag: { gesture in
                       guard session.isReady, scale > 0 else { return }
                       let base = drag ?? (session.range, session.isPlaying)
                       drag = base
                       session.move(edge, to: (edge == .end ? base.range.end : base.range.start) + gesture.translation.width / scale, from: base.range)
                   },
                   onDrop: {
                       let resume = drag?.resume == true
                       drag = nil
                       if resume { session.seek(to: session.range.start); session.play() }
                   },
                   onClick: { session.seek(to: ($0.x - Self.handleWidth) / max(scale, 0.0001)) })
    }

    fileprivate struct TrimHandle: ViewModifier {
        var session: TrimSession
        var edge: ClipRange.Edge
        var label: String
        var focusedHandle: FocusState<ClipRange.Edge?>.Binding
        var onDrag: (DragGesture.Value) -> Void
        var onDrop: () -> Void
        var onClick: (CGPoint) -> Void

        private var time: Double { edge == .end ? session.range.end : session.range.start }

        func body(content: Content) -> some View {
            content
                .pointerStyle(edge == .both ? .grabIdle : .frameResize(position: edge == .start ? .leading : .trailing))
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(TrimTimeline.space))
                    .onChanged { focusedHandle.wrappedValue = edge; onDrag($0) }
                    .onEnded { _ in onDrop() })
                .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(TrimTimeline.space)).onEnded {
                    focusedHandle.wrappedValue = edge
                    if edge == .both { onClick($0.location) }
                })
                .focusable()
                .focused(focusedHandle, equals: edge)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end], phases: [.down, .repeat]) { press in
                    switch press.key {
                    case .home: session.move(edge, to: 0)
                    case .end: session.move(edge, to: session.duration)
                    default: step(press.key == .leftArrow ? -1 : 1, large: press.modifiers.contains(.shift))
                    }
                    return .handled
                }
                .help("Drag, or press the arrow keys. Hold Shift to move by a second.")
                .accessibilityElement()
                .accessibilityLabel(label)
                .accessibilityValue(ClipRange.format(time))
                .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1, large: false) }
        }

        private func step(_ direction: Double, large: Bool) {
            session.move(edge, to: time + direction * (large ? 1 : 0.1))
        }
    }
}

private struct TrimTimeField: View {
    var title: String
    var field: TrimSession.Field
    var session: TrimSession
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: Binding(get: { session.text(field) }, set: { session.type($0, in: field) }))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 72)
                .focused($focused)
                .onSubmit { session.commitText(field) }
                .onChange(of: focused) { _, focused in if !focused { session.commitText(field) } }
        }
        .fixedSize()
        .help("Type a time, like 12.5 or 1:05")
    }
}

/// Plain video output, without AVKit's own controls.
private struct PlayerLayerView: NSViewRepresentable {
    var player: AVPlayer

    final class PlayerView: NSView {
        let playerLayer = AVPlayerLayer()

        init(player: AVPlayer) {
            super.init(frame: .zero)
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspect
            wantsLayer = true
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> PlayerView { PlayerView(player: player) }
    func updateNSView(_ view: PlayerView, context: Context) {}
}
