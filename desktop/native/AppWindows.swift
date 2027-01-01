import AppKit
import SwiftUI

// The app's own windows besides the editor: Settings and Keyboard Shortcuts. Their contents are
// the original app's views.

/// Wires the updater's UI and safe-quit hooks. Idempotent and safe to call from any entry point.
@MainActor func wireUpdater() {
    let updater = UpdateController.shared
    if updater.onRequestShowWindow == nil {
        updater.onRequestShowWindow = { UpdateWindow.show() }
    }
    if updater.onRequestSafeQuit == nil {
        updater.onRequestSafeQuit = { WelcomeWindow.requestQuit() }
    }
}

/// The original's Settings scene, which macOS gives its toolbar tabs and remembers in place.
@MainActor private enum SettingsWindow {
    private static let scene = {
        let scene = NSHostingSceneRepresentation {
            Settings {
                SettingsView(updatesTab: { AnyView(UpdateSettingsView()) })
            }
        }
        NSApp.addSceneRepresentation(scene)
        return scene
    }()
    private static var keys: Any?

    static func show() {
        Preferences.register()
        wireUpdater()
        scene.environment.openSettings()
        guard keys == nil else { return }
        keys = closingKeys { $0.identifier?.rawValue.contains("Settings") == true }
    }
}

/// Lets esc and ⌘W close windows that `ours` picks. Menus see keys first, and would close or edit
/// the project behind them.
@MainActor private func closingKeys(_ ours: @escaping @MainActor (NSWindow) -> Bool) -> Any? {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        MainActor.assumeIsolated {
            guard let window = event.window, ours(window) else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard event.keyCode == 53 || (flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w") else { return event }
            window.close()
            return nil
        }
    }
}

@MainActor private enum ShortcutsWindow {
    private static var window: NSWindow?
    private static var keys: Any?

    static func show() {
        if window == nil {
            let host = NSHostingController(rootView: ShortcutsView())
            host.sizingOptions = .preferredContentSize
            let made = NSWindow(contentViewController: host)
            made.title = "Keyboard Shortcuts"
            made.styleMask = [.titled, .closable]
            made.isReleasedWhenClosed = false
            made.layoutIfNeeded()
            made.center()
            window = made
            keys = closingKeys { $0 === window }
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Tells each editor about the General settings when it opens and whenever they change.
@MainActor enum PreferenceSync {
    private static var watching = false

    static func start(_ model: StudioModel) {
        send(to: model)
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudioModel.open.values.forEach(send) }
        }
    }

    private static func send(to model: StudioModel) {
        let now = ["snapping": Preferences.snapping, "seams": Preferences.showSeams, "play": Preferences.playAnimatedMedia]
        guard now != model.preferences else { return }
        model.preferences = now
        model.send("preferences", now)
    }
}

// These run after Rust returns, since showing a window calls back into GPUI.

@MainActor @_cdecl("studio_settings")
public func studioSettings() { DispatchQueue.main.async { SettingsWindow.show() } }

@MainActor @_cdecl("studio_shortcuts")
public func studioShortcuts() { DispatchQueue.main.async { ShortcutsWindow.show() } }

@MainActor @_cdecl("studio_start_updater")
public func studioStartUpdater() {
    DispatchQueue.main.async {
        Preferences.register()
        wireUpdater()
        UpdateController.shared.startAutomaticChecksIfNeeded()
    }
}

@MainActor @_cdecl("studio_quit_cancelled")
public func studioQuitCancelled() {
    DispatchQueue.main.async {
        UpdateController.shared.handleQuitCancelled()
    }
}

/// What every Mac app does with itself and the window in front. GPUI's menus have none of these.
@MainActor @_cdecl("studio_system")
public func studioSystem(_ what: UnsafePointer<CChar>) {
    let what = String(cString: what)
    DispatchQueue.main.async {
        let window = NSApp.keyWindow
        switch what {
        case "about": NSApp.orderFrontStandardAboutPanel(nil)
        case "checkForUpdates":
            Preferences.register()
            wireUpdater()
            UpdateController.shared.checkManually()
        case "hide": NSApp.hide(nil)
        case "hideOthers": NSApp.hideOtherApplications(nil)
        case "showAll": NSApp.unhideAllApplications(nil)
        case "minimize": window?.performMiniaturize(nil)
        case "zoom": window?.performZoom(nil)
        case "fullScreen": if window?.styleMask.contains(.resizable) == true { window?.toggleFullScreen(nil) }
        case "front": NSApp.arrangeInFront(nil)
        case "licenses":
            if let url = Bundle.main.url(forResource: "Third-Party Licenses", withExtension: "txt") { NSWorkspace.shared.open(url) }
        default: break
        }
    }
}

/// Shows one part of the editor, as menus and shortcuts ask for it.
@MainActor @_cdecl("studio_show")
public func studioShow(_ id: UInt64, _ what: UnsafePointer<CChar>) {
    let what = String(cString: what)
    DispatchQueue.main.async { StudioModel.open[id]?.show(what) }
}

extension StudioModel {
    func show(_ what: String) {
        switch what {
        case "palette": palette == nil ? openPalette() : closePalette()
        case "inspector": withAnimation { showsInspector.toggle() }
        case "layers":
            showsInspector = true
            inspectorTab = .layers
        case "rename":
            guard state.selection.count == 1 else { return }
            showsInspector = true
            inspectorTab = .design
            renameRequest = state.selected
        default:
            guard let tab = StudioSidebarTab(rawValue: what) else { return }
            sidebarTab = tab
            if columns == .detailOnly { withAnimation { columns = .all } }
        }
    }
}
