import AppKit
import os
import SwiftUI

/// What the phone preview window shows and which slide is up. Shared by the window (keys, full
/// screen) and its SwiftUI content. Ported from `macos/OpenSCRL/Editor/Preview/PhonePreview.swift`.
@MainActor @Observable
final class StudioPhonePreviewState {
    enum Mode: Hashable { case feed, grid }
    var mode: Mode = .feed
    var index = 0
    var isFullScreen = false
}

/// A live preview window that shows the current carousel on a phone: swiping through the post in
/// the feed (or as a story, for tall formats) and the 3:4 crop on the profile grid.
@MainActor
final class StudioPhonePreviewWindow: NSWindow, NSWindowDelegate {
    private weak var model: StudioModel?
    private let previewState = StudioPhonePreviewState()

    static func show(_ model: StudioModel, fullScreen: Bool = false) {
        guard !model.slides.isEmpty else { return }
        let window = model.preview ?? StudioPhonePreviewWindow(model: model)
        model.preview = window
        window.title = "Preview — \(model.state.name)"
        window.previewState.index = min(model.state.active, max(0, model.slides.count - 1))
        window.makeKeyAndOrderFront(nil)
        if fullScreen && !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    private init(model: StudioModel) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 940),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        title = "Preview — \(model.state.name)"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.043, alpha: 1)
        collectionBehavior.insert(.fullScreenPrimary)
        contentMinSize = NSSize(width: 420, height: 620)
        delegate = self
        contentView = NSHostingView(rootView: StudioPhonePreviewView(model: model, state: previewState, window: self))
        center()
        setFrameAutosaveName("PhonePreview")
    }

    func windowDidEnterFullScreen(_ notification: Notification) { previewState.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { previewState.isFullScreen = false }

    override func close() {
        model?.preview = nil
        super.close()
    }

    /// Escape leaves full screen first, then closes the preview.
    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) } else { close() }
    }

    override func keyDown(with event: NSEvent) {
        if !handlePreviewKey(event) { super.keyDown(with: event) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && handlePreviewKey(event) { return }
        super.sendEvent(event)
    }

    private func handlePreviewKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        let count = max(1, model?.slides.count ?? 0)
        switch event.keyCode {
        case 123 where previewState.mode == .feed:
            previewState.index = max(0, previewState.index - 1)
        case 124 where previewState.mode == .feed, 49 where previewState.mode == .feed:
            previewState.index = min(count - 1, previewState.index + 1)
        case 3:
            toggleFullScreen(nil) // F
        case 53:
            cancelOperation(nil)
        default:
            return false
        }
        return true
    }
}

@MainActor @_cdecl("studio_phone_preview")
public func studioPhonePreview(_ id: UInt64, _ fullScreen: Bool) {
    guard let model = StudioModel.open[id] else { return }
    StudioPhonePreviewWindow.show(model, fullScreen: fullScreen)
}

// MARK: - Slide Render Cache

@MainActor
private final class PhonePreviewCache {
    static let shared = PhonePreviewCache()
    private let images = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()

    init() {
        images.totalCostLimit = 64 * 1024 * 1024
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
    }

    func load(_ request: String) async -> CGImage? {
        if let cached = images.object(forKey: request as NSString) { return cached }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                queue.addOperation {
                    done.resume(returning: cancelled.withLock { $0 } ? nil : autoreleasepool {
                        StudioRenderer.preview(request, maxEdge: 880)
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        if let image {
            images.setObject(image, forKey: request as NSString, cost: image.bytesPerRow * image.height)
        }
        return image
    }
}

// MARK: - Content

private let screenRatio: CGFloat = 2.165
private let referenceWidth: CGFloat = 390
private let bezel: CGFloat = 11
private let gridRatio: CGFloat = 3 / 4
private let instagramBlue = Color(red: 0, green: 0.584, blue: 0.965)

private func previewHandle(for name: String) -> String {
    let lowered = name.trimmingCharacters(in: .whitespaces).lowercased()
    var out = ""
    var lastDot = false
    for ch in lowered {
        if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") { out.append(ch); lastDot = false }
        else if !lastDot { out.append("."); lastDot = true }
    }
    let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return trimmed.isEmpty ? "your.account" : trimmed
}

private struct StudioPhonePreviewView: View {
    var model: StudioModel
    @Bindable var state: StudioPhonePreviewState
    weak var window: NSWindow?

    var body: some View {
        let ratio = model.state.height > 0 ? model.state.width / model.state.height : 0.8
        let story = ratio < 0.7
        GeometryReader { geo in
            let chrome: CGFloat = state.isFullScreen ? 40 : 128
            let screenHeight = max(
                240,
                min(
                    844,
                    geo.size.height - chrome - bezel * 2,
                    (geo.size.width - 40 - bezel * 2) * screenRatio
                )
            )
            let screenWidth = screenHeight / screenRatio
            let displayScale = screenWidth / referenceWidth
            VStack(spacing: 0) {
                if !state.isFullScreen {
                    topBar(story: story, compact: geo.size.width < 600)
                }
                HStack(spacing: 40) {
                    PhoneFrame(width: referenceWidth, height: referenceWidth * screenRatio) {
                        switch state.mode {
                        case .grid:
                            GridScreen(model: model, width: referenceWidth)
                        case .feed:
                            if story {
                                StoryScreen(model: model, state: state, width: referenceWidth, height: referenceWidth * screenRatio)
                            } else {
                                FeedScreen(model: model, state: state, width: referenceWidth)
                            }
                        }
                    }
                    .scaleEffect(displayScale)
                    .frame(
                        width: (referenceWidth + bezel * 2) * displayScale,
                        height: (referenceWidth * screenRatio + bezel * 2) * displayScale
                    )
                    if state.mode == .grid && !state.isFullScreen && geo.size.width > 760 {
                        CropGuide(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !state.isFullScreen && state.mode == .feed && model.slides.count > 1 {
                    Text("Swipe with two fingers, or use ← → to flip through slides.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 14)
                }
            }
        }
        .background(Color(red: 0.035, green: 0.035, blue: 0.043))
        .preferredColorScheme(.dark)
        .overlay(alignment: .topTrailing) {
            if state.isFullScreen {
                Button { window?.toggleFullScreen(nil) } label: {
                    Label("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .padding(16)
                .help("Exit full screen (Esc)")
            }
        }
        .onChange(of: model.slides.map(\.id)) { _, ids in
            state.index = min(state.index, max(0, ids.count - 1))
        }
        .onChange(of: model.state.name) { _, name in
            window?.title = "Preview — \(name)"
        }
    }

    private func topBar(story: Bool, compact: Bool) -> some View {
        HStack(spacing: 12) {
            if !compact { Text("Preview").font(.headline) }
            Picker("Preview", selection: $state.mode) {
                Text(story ? "Story" : "Feed").tag(StudioPhonePreviewState.Mode.feed)
                Text("Profile Grid").tag(StudioPhonePreviewState.Mode.grid)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Button { window?.toggleFullScreen(nil) } label: {
                if compact { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                else { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
            }
            .accessibilityLabel("Full Screen")
            .help("Full screen (F or ⌃⌘F)")
        }
        .padding(.leading, 84)
        .padding(.trailing, 16)
        .frame(height: 52)
    }
}

/// An iPhone-sized screen inside a bezel.
private struct PhoneFrame<Content: View>: View {
    var width: CGFloat
    var height: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width, height: height)
            .background(.white)
            .overlay(alignment: .bottom) {
                Capsule().fill(.black.opacity(0.8)).frame(width: 120, height: 5).padding(.bottom, 8).allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))
            .padding(bezel)
            .background(RoundedRectangle(cornerRadius: 54, style: .continuous).fill(Color(red: 0.106, green: 0.106, blue: 0.122)))
            .overlay(RoundedRectangle(cornerRadius: 54, style: .continuous).strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.7), radius: 50, y: 30)
    }
}

/// One slide cover-fitted into its frame, rendered live with the GPU scene renderer.
private struct PreviewSlideView: View {
    var slide: StudioState.SlideInfo?
    @State private var image: CGImage?

    var body: some View {
        let request = slide?.request ?? ""
        Color.black.opacity(0.04)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: request) {
                guard !request.isEmpty else { image = nil; return }
                if let rendered = await PhonePreviewCache.shared.load(request), !Task.isCancelled {
                    image = rendered
                }
            }
    }
}

/// Pages through the slides with native trackpad swipes, plus hover arrows like the original app.
private struct PreviewCarousel: View {
    var model: StudioModel
    @Bindable var state: StudioPhonePreviewState
    var width: CGFloat
    var height: CGFloat
    var showsCount = true
    @State private var position: Int?
    @State private var hovering = false

    var body: some View {
        let slides = model.slides
        let count = slides.count
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    PreviewSlideView(slide: slides[i])
                        .frame(width: width, height: height)
                        .id(i)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .frame(width: width, height: height)
        .overlay(alignment: .topTrailing) {
            if showsCount && count > 1 {
                Text("\(state.index + 1)/\(count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .padding(10)
            }
        }
        .overlay {
            if hovering && count > 1 {
                HStack {
                    arrow("chevron.left", label: "Previous slide", disabled: state.index == 0) { state.index -= 1 }
                    Spacer()
                    arrow("chevron.right", label: "Next slide", disabled: state.index >= count - 1) { state.index += 1 }
                }
                .padding(.horizontal, 8)
            }
        }
        .onHover { hovering = $0 }
        .onAppear { position = state.index }
        .onChange(of: position) { _, next in if let next, next != state.index { state.index = next } }
        .onChange(of: state.index) { _, next in
            if position != next { withAnimation(.snappy(duration: 0.3)) { position = next } }
        }
    }

    private func arrow(_ symbol: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(white: 0.15))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(0.88)))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .opacity(disabled ? 0 : 1)
        .disabled(disabled)
    }
}

private struct Avatar: View {
    var size: CGFloat
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(red: 0.65, green: 0.55, blue: 0.98), Color(red: 0.85, green: 0.28, blue: 0.94)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .padding(2)
            .background(Circle().fill(AngularGradient(colors: [.yellow, .pink, .purple, .yellow], center: .center)))
            .frame(width: size, height: size)
    }
}

private struct StatusBar: View {
    var dark = false
    var body: some View {
        let color: Color = dark ? .white : .black
        ZStack {
            HStack {
                Text("9:41").font(.system(size: 14, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "cellularbars")
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                }
                .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 26)
            Capsule().fill(.black).frame(width: 92, height: 26).offset(y: -2)
        }
        .foregroundStyle(color)
        .frame(height: 44)
    }
}

private struct FeedScreen: View {
    var model: StudioModel
    @Bindable var state: StudioPhonePreviewState
    var width: CGFloat

    var body: some View {
        let count = model.slides.count
        let name = model.state.name
        let account = previewHandle(for: name)
        let formatRatio = model.state.height > 0 ? model.state.width / model.state.height : 0.8
        // Feed posts show between 1.91:1 and 3:4; taller formats are cropped to 3:4.
        let ratio = max(0.75, min(1.91, formatRatio))
        VStack(spacing: 0) {
            StatusBar()
            HStack {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text("Posts").font(.system(size: 15, weight: .semibold))
                Spacer()
                Color.clear.frame(width: 18)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.06)).frame(height: 1) }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Avatar(size: 32)
                        Text(account).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Image(systemName: "ellipsis")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 48)
                    PreviewCarousel(model: model, state: state, width: width, height: width / ratio)
                    ZStack {
                        HStack(spacing: 15) {
                            Image(systemName: "heart")
                            Image(systemName: "bubble.right").scaleEffect(x: -1)
                            Image(systemName: "paperplane")
                            Spacer()
                            Image(systemName: "bookmark")
                        }
                        .font(.system(size: 21))
                        if count > 1 {
                            HStack(spacing: 4) {
                                ForEach(0..<count, id: \.self) { i in
                                    Circle().fill(i == state.index ? instagramBlue : .black.opacity(0.2)).frame(width: i == state.index ? 6 : 5)
                                }
                            }
                            .animation(.snappy(duration: 0.2), value: state.index)
                            .accessibilityLabel("Slide \(state.index + 1) of \(count)")
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1,284 likes").fontWeight(.semibold)
                        Text("\(Text(account).fontWeight(.semibold)) \(name) · Swipe through →")
                        Text("View all 24 comments").foregroundStyle(.black.opacity(0.45))
                        Text("JUST NOW").font(.system(size: 10)).kerning(0.4).foregroundStyle(.black.opacity(0.4))
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 24)
                }
            }
        }
        .foregroundStyle(.black)
        .background(.white)
    }
}

private struct StoryScreen: View {
    var model: StudioModel
    @Bindable var state: StudioPhonePreviewState
    var width: CGFloat
    var height: CGFloat

    var body: some View {
        let count = model.slides.count
        let account = previewHandle(for: model.state.name)
        PreviewCarousel(model: model, state: state, width: width, height: height, showsCount: false)
            .overlay(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusBar(dark: true)
                    HStack(spacing: 4) {
                        ForEach(0..<count, id: \.self) { i in
                            Capsule().fill(i <= state.index ? .white : .white.opacity(0.35)).frame(height: 2.5)
                        }
                    }
                    .padding(.horizontal, 10)
                    HStack(spacing: 8) {
                        Avatar(size: 30)
                        Text(account).fontWeight(.semibold)
                        Text("1m").foregroundStyle(.white.opacity(0.7))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 30)
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
            }
            .background(.black)
    }
}

private let placeholderTones: [Color] = [
    "#e8e3dc", "#d9dde3", "#e5dde6", "#dde5df", "#ece6d8", "#dad9e4", "#e4dcd6", "#d7e1e6",
].map { HexColor.color($0) }

private struct GridScreen: View {
    var model: StudioModel
    var width: CGFloat

    var body: some View {
        let name = model.state.name
        let account = previewHandle(for: name)
        let tileW = (width - 2) / 3
        let tileH = tileW / gridRatio
        let columns = Array(repeating: GridItem(.fixed(tileW), spacing: 1), count: 3)
        VStack(spacing: 0) {
            StatusBar()
            Text(account).font(.system(size: 15, weight: .semibold)).frame(height: 40)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 20) {
                        Avatar(size: 76)
                        ForEach([("48", "posts"), ("2,031", "followers"), ("312", "following")], id: \.1) { n, label in
                            VStack(spacing: 1) {
                                Text(n).font(.system(size: 15, weight: .bold))
                                Text(label).font(.system(size: 12))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).fontWeight(.bold)
                        Text("Made with Open-SCRL").foregroundStyle(.black.opacity(0.55))
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 16).padding(.bottom, 10)
                    HStack(spacing: 6) {
                        ForEach(["Edit profile", "Share profile"], id: \.self) { label in
                            Text(label).font(.system(size: 12, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.06)))
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                    HStack(spacing: 0) {
                        Image(systemName: "squareshape.split.3x3").frame(maxWidth: .infinity).padding(.vertical, 8)
                            .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1) }
                        Image(systemName: "square.on.square").frame(maxWidth: .infinity).padding(.vertical, 8).foregroundStyle(.black.opacity(0.35))
                    }
                    .font(.system(size: 18))
                    .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.1)).frame(height: 1) }
                    LazyVGrid(columns: columns, spacing: 1) {
                        PreviewSlideView(slide: model.slides.first)
                            .frame(width: tileW, height: tileH)
                            .overlay(alignment: .topTrailing) {
                                if model.slides.count > 1 {
                                    Image(systemName: "square.on.square.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.white)
                                        .shadow(color: .black.opacity(0.4), radius: 2)
                                        .padding(6)
                                }
                            }
                        ForEach(0..<placeholderTones.count, id: \.self) { i in
                            LinearGradient(
                                colors: [placeholderTones[i], placeholderTones[(i + 3) % placeholderTones.count]],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .frame(width: tileW, height: tileH)
                        }
                    }
                }
            }
        }
        .foregroundStyle(.black)
        .background(.white)
    }
}

/// The first slide with Instagram's 3:4 profile-grid crop outlined.
private struct CropGuide: View {
    var model: StudioModel

    var body: some View {
        let ratio = model.state.height > 0 ? model.state.width / model.state.height : 0.8
        let width: CGFloat = 248, height = width / ratio
        let crop = ratio > gridRatio ? CGSize(width: height * gridRatio, height: height) : CGSize(width: width, height: width / gridRatio)
        let matches = abs(ratio - gridRatio) < 0.01
        VStack(alignment: .leading, spacing: 6) {
            Text("Profile Grid Crop").font(.headline)
            Text(matches ? "Your format already matches the 3:4 grid, so nothing is cropped."
                         : "Your profile shows the first slide cropped to 3:4. Keep faces and titles inside the frame.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PreviewSlideView(slide: model.slides.first)
                .frame(width: width, height: height)
                .overlay {
                    if !matches {
                        ZStack {
                            Rectangle().fill(.black.opacity(0.55))
                                .mask {
                                    Rectangle().overlay {
                                        Rectangle().frame(width: crop.width, height: crop.height).blendMode(.destinationOut)
                                    }.compositingGroup()
                                }
                            RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 2).frame(width: crop.width, height: crop.height)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.top, 6)
        }
        .frame(width: 248)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}
