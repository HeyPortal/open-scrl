import AppKit
import SwiftUI

// File ▸ Rename… and Move To…. These ask, and Rust does the rest.

struct RenameSheet: View {
    var model: StudioModel
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename “\(model.state.name)”").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(rename)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.isRenaming = false }.keyboardShortcut(.cancelAction)
                Button("Rename", action: rename).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            name = model.state.name
            focused = true
        }
    }

    private func rename() {
        // Return can reach both the field and the button.
        guard model.isRenaming, !trimmed.isEmpty else { return }
        model.isRenaming = false
        if trimmed != model.state.name { model.send("renameProject", ["value": trimmed]) }
    }
}

/// Asks for a project's new name, or for the folder to move it to.
@MainActor @_cdecl("studio_ask_where")
public func studioAskWhere(_ id: UInt64, _ rename: Bool, _ path: UnsafePointer<CChar>) {
    let project = URL(fileURLWithPath: String(cString: path))
    // After Rust returns, since showing a window calls back into GPUI.
    DispatchQueue.main.async {
        guard let model = StudioModel.open[id], let window = model.window, window.attachedSheet == nil else { return }
        if rename { return model.isRenaming = true }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Move"
        panel.message = "Choose a folder for “\(project.deletingPathExtension().lastPathComponent)”."
        panel.directoryURL = project.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url else { return }
            model.send("moveProject", ["path": folder.path])
        }
    }
}

/// Moves a project to another disk: it's copied there, then removed here. Works on any thread.
@_cdecl("studio_move_item")
public func studioMoveItem(
    _ from: UnsafePointer<CChar>, _ to: UnsafePointer<CChar>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Bool {
    do {
        try FileManager.default.moveItem(at: URL(fileURLWithPath: String(cString: from)), to: URL(fileURLWithPath: String(cString: to)))
        return true
    } catch {
        errorOut?.pointee = strdup(error.localizedDescription)
        return false
    }
}
