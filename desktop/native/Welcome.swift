import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The window the app opens with, ported from the Mac app's WelcomeView.swift. Choices go to Rust as JSON, which opens the project.

/// Projects this app opened or saved, which macOS remembers. `SCRL_RECENTS` is a colon-separated list to show instead, for tests.
@MainActor private enum Recents {
    static let listed = ProcessInfo.processInfo.environment["SCRL_RECENTS"]

    static var urls: [URL] {
        if let listed { return listed.split(separator: ":").map { URL(fileURLWithPath: String($0)) } }
        return NSDocumentController.shared.recentDocumentURLs.filter { $0.pathExtension == "openscrl" }
    }

    static func note(_ url: URL) {
        if listed == nil { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }
}

private struct RecentProject: Identifiable {
    var url: URL
    var name: String
    var formatName: String
    var aspectRatio: Double
    var slideCount: Int
    var modified: Date?
    var thumbnail: NSImage?
    var id: URL { url }

    nonisolated static func load(_ url: URL) -> RecentProject? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var project = RecentProject(url: url, name: url.deletingPathExtension().lastPathComponent, formatName: "", aspectRatio: 0.8, slideCount: 0)
        if let data = try? Data(contentsOf: url.appending(path: "project.json")), let file = try? ProjectFile.decode(data) {
            project.formatName = file.format.name
            project.aspectRatio = file.format.aspectRatio
            project.slideCount = file.slideOrder.count
        }
        project.thumbnail = NSImage(contentsOf: url.appending(path: "QuickLook/Thumbnail.png"))
        project.modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return project
    }
}

private struct WelcomeView: View {
    var create: (CanvasFormat) -> Void
    var open: (URL) -> Void
    var browse: () -> Void
    @State private var format = Preferences.defaultFormat
    @State private var recents: [RecentProject] = []
    @State private var query = ""
    private let formatColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 2)

    var body: some View {
        HStack(spacing: 0) {
            newProjectColumn
                .frame(width: 360)
            recentsColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background.opacity(0.55))
        }
        .frame(width: 920, height: 580)
        .task { await loadRecents() }
    }

    private var newProjectColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open-SCRL").font(.title.weight(.bold))
                    Text("Photo grids & seamless carousels").foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 28)

            Text("New Project").font(.headline).padding(.bottom, 10)
            LazyVGrid(columns: formatColumns, spacing: 6) {
                ForEach(CanvasFormat.presets) { preset in
                    FormatCard(format: preset, selected: preset == format) { format = preset }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { create(preset) })
                }
            }
            Button { create(format) } label: {
                Text("Create \(format.name) Project").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 14)

            Spacer()

            Button(action: browse) {
                Label("Open Existing Project…", systemImage: "folder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)

            Label("Projects are files on this Mac. Nothing is uploaded.", systemImage: "lock.laptopcomputer")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 12)
        }
        .padding(28)
    }

    private var filtered: [RecentProject] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? recents : recents.filter { $0.name.lowercased().contains(q) || $0.formatName.lowercased().contains(q) }
    }

    private var recentsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            WelcomeUpdateBanner()
            HStack {
                Text("Recent Projects").font(.headline)
                Spacer()
                if !recents.isEmpty {
                    TextField("Search", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                }
            }
            if recents.isEmpty {
                ContentUnavailableView {
                    Label("No Recent Projects", systemImage: "rectangle.stack")
                } description: {
                    Text("Projects you create or open appear here. Pick a format on the left to start.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 14)], spacing: 16) {
                        ForEach(filtered) { project in
                            RecentProjectCard(project: project) { open(project.url) }
                                .contextMenu {
                                    Button("Open") { open(project.url) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(24)
        .animation(.snappy, value: UpdateController.shared.bannerRelease?.tagName)
    }

    private func loadRecents() async {
        let urls = Recents.urls
        recents = await Task.detached { urls.compactMap(RecentProject.load) }.value
    }
}

private struct RecentProjectCard: View {
    var project: RecentProject
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5))
                    Group {
                        if let thumbnail = project.thumbnail {
                            Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                        } else {
                            RoundedRectangle(cornerRadius: 3).fill(.secondary.opacity(0.3)).aspectRatio(project.aspectRatio, contentMode: .fit)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                    .padding(14)
                }
                .frame(height: 150)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(hovering ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(project.url.path)
    }

    private var detail: String {
        var parts: [String] = []
        if !project.formatName.isEmpty { parts.append(project.formatName) }
        if project.slideCount > 0 { parts.append("\(project.slideCount) slide\(project.slideCount == 1 ? "" : "s")") }
        if let date = project.modified { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}

private struct FormatCard: View {
    var format: CanvasFormat
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                FormatGlyph(format: format, maxSize: CGSize(width: 24, height: 28), selected: selected)
                    .frame(width: 24, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(format.name).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                    Text("\(Int(format.width))×\(Int(format.height))").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(FormatCardStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A small rectangle showing a canvas format's proportions.
private struct FormatGlyph: View {
    var format: CanvasFormat
    var maxSize: CGSize
    var selected: Bool

    var body: some View {
        let ratio = format.aspectRatio
        let size = ratio >= maxSize.width / maxSize.height
            ? CGSize(width: maxSize.width, height: maxSize.width / ratio)
            : CGSize(width: maxSize.height * ratio, height: maxSize.height)
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.45)))
            .frame(width: size.width, height: size.height)
            .frame(width: maxSize.width, height: maxSize.height)
    }
}

private struct FormatCardStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, selected: selected)
    }

    private struct Tile: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(6)
                .frame(maxWidth: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.9 : 0.45)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1.5)
                }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hovering = $0 }
        }
    }
}

@MainActor final class WelcomeWindow {
    static let shared = WelcomeWindow()
    var callback: (@convention(c) (UnsafePointer<CChar>) -> Void)?
    private var window: NSWindow?

    static func requestQuit() {
        if shared.callback != nil {
            shared.send(["kind": "quit", "command": "quit"])
        } else {
            NSApp.terminate(nil)
        }
    }

    func show() {
        if let window { return window.makeKeyAndOrderFront(nil) }
        Preferences.register()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Welcome to Open-SCRL"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let glass = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 920, height: 580))
        glass.material = .underWindowBackground
        let host = NSHostingView(rootView: WelcomeView(
            create: { [weak self] in self?.send(["command": "new", "name": $0.name, "width": $0.width, "height": $0.height]) },
            open: { [weak self] in self?.open($0) },
            browse: { [weak self] in self?.browse() }))
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.addSubview(host)
        window.contentView = glass
        // The panes start below the title bar and their backgrounds run up behind it.
        window.setContentSize(NSSize(width: 920, height: 580 + glass.safeAreaInsets.top))
        window.center()
        // Menus see keys first, so a search field has to take its own.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            MainActor.assumeIsolated {
                guard let window, event.window === window, let text = window.firstResponder as? NSText else { return event }
                return studioTextKey(event, in: text) ? nil : event
            }
        }
        var closing: NSObjectProtocol?
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let closing { NotificationCenter.default.removeObserver(closing) }
            MainActor.assumeIsolated { self?.window = nil }
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func browse() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType("com.heyportal.openscrl.project") ?? .package]
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { panel.urls.forEach { self?.open($0) } }
        }
    }

    func fail(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The project couldn’t be opened."
        alert.informativeText = message
        if let window = window ?? NSApp.mainWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    func open(_ url: URL) { send(["command": "open", "path": url.path]) }

    private func send(_ command: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return }
        String(decoding: data, as: UTF8.self).withCString { callback?($0) }
    }
}

// These run after Rust returns, since opening and closing windows calls back into GPUI.

@MainActor @_cdecl("studio_welcome")
public func studioWelcome(_ callback: @convention(c) (UnsafePointer<CChar>) -> Void) {
    WelcomeWindow.shared.callback = callback
    DispatchQueue.main.async { WelcomeWindow.shared.show() }
}

@MainActor @_cdecl("studio_welcome_close")
public func studioWelcomeClose() { DispatchQueue.main.async { WelcomeWindow.shared.close() } }

@MainActor @_cdecl("studio_welcome_browse")
public func studioWelcomeBrowse(_ callback: @convention(c) (UnsafePointer<CChar>) -> Void) {
    WelcomeWindow.shared.callback = callback
    DispatchQueue.main.async { WelcomeWindow.shared.browse() }
}

@MainActor @_cdecl("studio_welcome_error")
public func studioWelcomeError(_ message: UnsafePointer<CChar>) {
    let message = String(cString: message)
    DispatchQueue.main.async { WelcomeWindow.shared.fail(message) }
}

/// Answers right away, so an app that's still starting knows not to show the welcome window.
@MainActor @_cdecl("studio_start_with")
public func studioStartWith(_ files: UnsafePointer<CChar>, _ callback: @convention(c) (UnsafePointer<CChar>) -> Void) {
    Preferences.register()
    let paths = (try? JSONDecoder().decode([String].self, from: Data(String(cString: files).utf8))) ?? []
    let usable = paths.filter { path in
        let url = URL(fileURLWithPath: path)
        guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
    }
    let format = Preferences.defaultFormat
    let choice: [String: Any] = ["command": "new", "name": format.name, "width": format.width, "height": format.height, "files": usable]
    guard !usable.isEmpty, let data = try? JSONSerialization.data(withJSONObject: choice) else { return }
    String(decoding: data, as: UTF8.self).withCString { callback($0) }
}

@MainActor @_cdecl("studio_recent")
public func studioRecent(_ path: UnsafePointer<CChar>) { Recents.note(URL(fileURLWithPath: String(cString: path))) }

/// Fills File ▸ Open Recent each time it opens.
@MainActor private final class RecentMenu: NSObject, NSMenuDelegate {
    static let shared = RecentMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = Recents.urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        for (url, name) in zip(urls, names) {
            // Projects of the same name are told apart by their folder.
            let same = names.filter { $0 == name }.count > 1
            let item = menu.addItem(withTitle: same ? "\(name) — \(url.deletingLastPathComponent().lastPathComponent)" : name, action: #selector(open(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: urls.isEmpty ? nil : #selector(clear), keyEquivalent: "")
        clear.target = self
    }

    @objc private func open(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        WelcomeWindow.shared.open(url)
    }

    @objc private func clear() { NSDocumentController.shared.clearRecentDocuments(nil) }
}

/// Takes over the empty Open Recent menu that Rust put in the File menu.
@MainActor @_cdecl("studio_recent_menu")
public func studioRecentMenu(_ callback: @convention(c) (UnsafePointer<CChar>) -> Void) {
    WelcomeWindow.shared.callback = callback
    DispatchQueue.main.async {
        NSApp.mainMenu?.items.lazy.compactMap { $0.submenu?.item(withTitle: "Open Recent")?.submenu }.first?.delegate = RecentMenu.shared
    }
}
