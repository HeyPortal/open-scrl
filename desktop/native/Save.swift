import AppKit
import Foundation
import ObjectiveC.runtime

/// Decodes `project.json` inside a staged package with the original Mac app's `ProjectFile`
/// to confirm it will open cleanly there before replacing the live package.
@_cdecl("studio_verify_package")
public func studioVerifyPackage(
    _ path: UnsafePointer<CChar>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Bool {
    let dir = URL(fileURLWithPath: String(cString: path))
    do {
        let data = try Data(contentsOf: dir.appending(path: "project.json"))
        _ = try ProjectFile.decode(data).makeProject()
        return true
    } catch {
        if let errorOut { errorOut.pointee = strdup(error.localizedDescription) }
        return false
    }
}

/// Atomically replaces `target` with `replacement` using `FileManager.replaceItemAt`.
/// On failure, `target` is untouched and `errorOut` receives a C string freed via `studio_free_cstring`.
@_cdecl("studio_replace_item")
public func studioReplaceItem(
    _ target: UnsafePointer<CChar>,
    _ replacement: UnsafePointer<CChar>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Bool {
    let dst = URL(fileURLWithPath: String(cString: target))
    let src = URL(fileURLWithPath: String(cString: replacement))
    do {
        _ = try FileManager.default.replaceItemAt(dst, withItemAt: src, backupItemName: nil, options: [])
        return true
    } catch {
        if let errorOut { errorOut.pointee = strdup(error.localizedDescription) }
        return false
    }
}

@_cdecl("studio_free_cstring")
public func studioFreeCString(_ ptr: UnsafeMutablePointer<CChar>?) {
    if let ptr { free(ptr) }
}

@MainActor private var quitGuardInstalled = false
@MainActor private var quitApproved = false

/// Installs `applicationShouldTerminate:` on GPUI's app delegate so Dock Quit and AppleEvents
/// also ask to save unsaved changes before terminating.
@MainActor func studioInstallQuitGuard() {
    guard !quitGuardInstalled, let delegate = NSApp.delegate,
          let cls: AnyClass = object_getClass(delegate) else { return }
    quitGuardInstalled = true
    let sel = #selector(NSApplicationDelegate.applicationShouldTerminate(_:))
    if class_getInstanceMethod(cls, sel) == nil {
        let block: @convention(block) (AnyObject, NSApplication) -> NSApplication.TerminateReply = { _, _ in
            MainActor.assumeIsolated {
                guard !quitApproved, let asked = StudioModel.open.values.first(where: { $0.unfinished && $0.callback != nil }) else { return .terminateNow }
                // The editors finish saving, and ask about what has nowhere to be saved.
                asked.send("quit")
                return .terminateCancel
            }
        }
        let imp = imp_implementationWithBlock(block)
        class_addMethod(cls, sel, imp, "Q@:@")
        // Re-assigning refreshes AppKit's cached delegate selector flags.
        NSApp.delegate = nil
        NSApp.delegate = delegate
    }
}

@MainActor @_cdecl("studio_allow_quit")
public func studioAllowQuit(_ allow: Bool) {
    quitApproved = allow
}
