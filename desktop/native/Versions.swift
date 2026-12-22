import AppKit
import SwiftUI

// Earlier versions of a project, which macOS keeps for it like any document's. Autosave writes
// over the project, so what was there when it opened stays available here.

struct StudioVersion: Identifiable, Equatable {
    var date: Date
    var thumbnail: NSImage?
    var id: Date { date }

    /// Newest first.
    nonisolated static func all(of project: URL) -> [StudioVersion] {
        found(project).compactMap { version in
            version.modificationDate.map { StudioVersion(date: $0, thumbnail: NSImage(contentsOf: version.url.appending(path: "QuickLook/Thumbnail.png"))) }
        }
    }

    /// Versions whose project can be read, newest first.
    nonisolated fileprivate static func found(_ project: URL) -> [NSFileVersion] {
        (NSFileVersion.otherVersionsOfItem(at: project) ?? [])
            .filter { $0.modificationDate != nil && FileManager.default.isReadableFile(atPath: $0.url.appending(path: "project.json").path) }
            .sorted { $0.modificationDate! > $1.modificationDate! }
    }
}

struct VersionsSheet: View {
    var model: StudioModel
    var versions: [StudioVersion]
    @State private var chosen: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Earlier Versions of “\(model.state.name)”").font(.headline)
            if versions.isEmpty {
                ContentUnavailableView("No Earlier Versions", systemImage: "clock.arrow.circlepath",
                                       description: Text("Open-SCRL keeps one each time you start changing a saved project, and every hour while you work."))
                    .frame(height: 280)
            } else {
                List(versions, selection: $chosen) { version in
                    HStack(spacing: 12) {
                        Group {
                            if let image = version.thumbnail { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: "photo").foregroundStyle(.secondary) }
                        }
                        .frame(width: 44, height: 54)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.date, format: .dateTime.weekday(.wide).month().day().hour().minute())
                            Text(version.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text("The project as it is now is kept as a version too.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(versions.isEmpty ? "Done" : "Cancel", role: .cancel) { model.versions = nil }.keyboardShortcut(.cancelAction)
                if !versions.isEmpty {
                    Button("Revert") {
                        guard let chosen else { return }
                        model.versions = nil
                        model.send("revert", ["date": chosen.timeIntervalSinceReferenceDate])
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Shows the versions of a window's project.
@MainActor @_cdecl("studio_versions")
public func studioVersions(_ id: UInt64, _ path: UnsafePointer<CChar>) {
    let project = URL(fileURLWithPath: String(cString: path))
    Task {
        let found = await Task.detached { StudioVersion.all(of: project) }.value
        StudioModel.open[id]?.versions = found
    }
}

/// Keeps the project on disk as a version. Works on any thread.
@_cdecl("studio_keep_version")
public func studioKeepVersion(_ path: UnsafePointer<CChar>) -> Bool {
    let project = URL(fileURLWithPath: String(cString: path))
    do {
        try NSFileVersion.addOfItem(at: project, withContentsOf: project).isDiscardable = true
        for old in StudioVersion.found(project).dropFirst(60) where old.isDiscardable { try? old.remove() }
        return true
    } catch {
        NSLog("Open-SCRL versions: %@", String(describing: error))
        return false
    }
}

/// Puts the version from `date` in the project's place. Works on any thread.
@_cdecl("studio_restore_version")
public func studioRestoreVersion(_ path: UnsafePointer<CChar>, _ date: Double) -> Bool {
    let project = URL(fileURLWithPath: String(cString: path))
    let version = StudioVersion.found(project).first { abs($0.modificationDate!.timeIntervalSinceReferenceDate - date) < 0.001 }
    do {
        guard let version else { return false }
        _ = try version.replaceItem(at: project)
        return true
    } catch {
        NSLog("Open-SCRL versions: %@", String(describing: error))
        return false
    }
}
