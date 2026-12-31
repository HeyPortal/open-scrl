import AppKit
import SwiftUI

// MARK: - Standalone Software Update Window

@MainActor enum UpdateWindow {
    private static var window: NSWindow?
    private static var keys: Any?
    private static var delegate: WindowDelegate?

    private final class WindowDelegate: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            !UpdateController.shared.isInstalling
        }
    }

    static func show() {
        Preferences.register()
        wireUpdater()
        if window == nil {
            let host = NSHostingController(rootView: UpdateWindowView(close: { close() }))
            host.sizingOptions = .preferredContentSize
            let made = NSWindow(contentViewController: host)
            made.title = "Software Update"
            made.styleMask = [.titled, .closable]
            made.isReleasedWhenClosed = false
            let windowDelegate = WindowDelegate()
            made.delegate = windowDelegate
            made.layoutIfNeeded()
            made.center()
            delegate = windowDelegate
            window = made
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated {
                    guard let win = window, event.window === win else { return event }
                    return handleKey(event) ? nil : event
                }
            }
        }
        window?.layoutIfNeeded()
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() {
        guard !UpdateController.shared.isInstalling else { return }
        window?.close()
    }

    private static func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        if event.keyCode == 53 && flags.isEmpty {
            let controller = UpdateController.shared
            switch controller.state {
            case .downloading, .verifying:
                controller.cancelDownload()
            case .available:
                controller.remindLater()
                close()
            case .installing:
                break
            case .idle, .checking, .upToDate, .readyForManualInstall, .error:
                close()
            }
            return true
        }
        return false
    }
}

// MARK: - Update Window Content

struct UpdateWindowView: View {
    var close: () -> Void

    var body: some View {
        let controller = UpdateController.shared
        VStack(alignment: .leading, spacing: 0) {
            switch controller.state {
            case .idle, .checking:
                checkingView
            case let .upToDate(currentVersion, build):
                upToDateView(currentVersion: currentVersion, build: build)
            case let .available(release):
                availableView(release: release, controller: controller)
            case let .downloading(release, progress, bytesWritten, totalBytes):
                downloadingView(
                    release: release,
                    progress: progress,
                    bytesWritten: bytesWritten,
                    totalBytes: totalBytes,
                    controller: controller
                )
            case let .verifying(release, stage):
                verifyingView(release: release, stage: stage, controller: controller)
            case let .readyForManualInstall(release, dmgURL, reason):
                manualInstallView(release: release, dmgURL: dmgURL, reason: reason, controller: controller)
            case let .installing(release):
                installingView(release: release)
            case let .error(message, release, canRetry):
                errorView(message: message, release: release, canRetry: canRetry, controller: controller)
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var checkingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Checking for updates…")
                        .font(.headline)
                    Text("Looking for new Mac releases on GitHub.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView()
                .progressViewStyle(.linear)
        }
    }

    private func upToDateView(currentVersion: String, build: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: .success)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Open-SCRL is up to date")
                        .font(.headline)
                    Text("Version \(currentVersion) (build \(build)) is the latest version.")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func availableView(release: UpdateRelease, controller: UpdateController) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                UpdateAppIcon(badge: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Open-SCRL \(release.version.description) is available")
                        .font(.headline)
                    Text(availableSubtitle(for: release, currentVersion: controller.currentVersionString))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    ReleaseNotesView(markdown: release.releaseNotes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(minHeight: 110, maxHeight: 210)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.quaternary.opacity(0.45))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                }

                Button {
                    controller.openReleasesPage(release.htmlURL)
                } label: {
                    Label("View full release on GitHub", systemImage: "arrow.up.right")
                        .font(.caption)
                }
                .buttonStyle(.link)
            }

            Label("Verified with SHA-256 against the GitHub release before installing.", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Skip This Version") {
                    controller.skipCurrentUpdate()
                    close()
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)

                Spacer()

                Button("Later") {
                    controller.remindLater()
                    close()
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)

                Button("Download & Install") {
                    controller.downloadAndInstall(release)
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
    }

    private func downloadingView(
        release: UpdateRelease,
        progress: Double?,
        bytesWritten: Int64,
        totalBytes: Int64,
        controller: UpdateController
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Downloading Open-SCRL \(release.version.description)…")
                        .font(.headline)
                    Text(downloadDetail(progress: progress, bytesWritten: bytesWritten, totalBytes: totalBytes))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Group {
                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    controller.cancelDownload()
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func verifyingView(
        release: UpdateRelease,
        stage: UpdateVerifyStage,
        controller: UpdateController
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verifyStageTitle(stage))
                        .font(.headline)
                    Text("Open-SCRL \(release.version.description)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView()
                .progressViewStyle(.linear)

            HStack {
                Spacer()
                Button("Cancel") {
                    controller.cancelDownload()
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func manualInstallView(
        release: UpdateRelease,
        dmgURL: URL,
        reason: String,
        controller: UpdateController
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: .success)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Open-SCRL \(release.version.description) is verified and ready")
                        .font(.headline)
                    Text("SHA-256 checksum and app bundle verified.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(reason)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Open the disk image and drag Open-SCRL to Applications to finish updating.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.quaternary.opacity(0.45))
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Reveal in Finder") {
                    controller.revealVerifiedDMG(dmgURL)
                }
                .buttonStyle(.glass)

                Button("Open Disk Image") {
                    controller.openVerifiedDMG(dmgURL)
                    close()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func installingView(release: UpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                UpdateAppIcon(badge: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Installing Open-SCRL \(release.version.description)…")
                        .font(.headline)
                    Text("Open-SCRL will relaunch automatically once open documents are saved.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ProgressView()
                .progressViewStyle(.linear)
        }
    }

    private func errorView(
        message: String,
        release: UpdateRelease?,
        canRetry: Bool,
        controller: UpdateController
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                UpdateAppIcon(badge: .warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn’t complete the update")
                        .font(.headline)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button("Open Releases Page") {
                    controller.openReleasesPage(release?.htmlURL)
                }
                .buttonStyle(.glass)

                Spacer()

                if canRetry {
                    Button("Close", action: close)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .keyboardShortcut(.cancelAction)

                    Button("Try Again") {
                        if let release {
                            controller.downloadAndInstall(release)
                        } else {
                            controller.checkManually()
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: close)
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func availableSubtitle(for release: UpdateRelease, currentVersion: String) -> String {
        var parts = ["You have \(currentVersion)"]
        if release.dmgSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: release.dmgSize, countStyle: .file))
        }
        if let publishedAt = release.publishedAt {
            parts.append(publishedAt.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.joined(separator: " · ")
    }

    private func downloadDetail(progress: Double?, bytesWritten: Int64, totalBytes: Int64) -> String {
        let written = ByteCountFormatter.string(fromByteCount: max(0, bytesWritten), countStyle: .file)
        if totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            if let progress {
                let pct = Int((min(max(progress, 0), 1) * 100).rounded())
                return "\(written) of \(total) · \(pct)%"
            }
            return "\(written) of \(total)"
        }
        if bytesWritten > 0 {
            return "\(written) downloaded"
        }
        return "Starting download…"
    }

    private func verifyStageTitle(_ stage: UpdateVerifyStage) -> String {
        switch stage {
        case .checksum: "Verifying SHA-256 checksum…"
        case .extracting: "Extracting update…"
        case .validating: "Validating application…"
        }
    }
}

// MARK: - App Icon With Status Badge

private struct UpdateAppIcon: View {
    enum Badge { case success, warning }
    var badge: Badge?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)

            if let badge {
                Group {
                    switch badge {
                    case .success:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, .green)
                    case .warning:
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.white, .orange)
                    }
                }
                .font(.system(size: 18, weight: .semibold))
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                .offset(x: 3, y: 3)
            }
        }
        .frame(width: 56, height: 56)
    }
}

// MARK: - Markdown Release Notes Renderer

private struct ReleaseNotesView: View {
    var markdown: String

    private enum LineKind {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    private var lines: [LineKind] {
        var result: [LineKind] = []
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("### ") {
                result.append(.heading(String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                result.append(.heading(String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                result.append(.bullet(String(trimmed.dropFirst(2))))
            } else {
                result.append(.paragraph(trimmed))
            }
        }
        return result
    }

    var body: some View {
        let parsed = lines
        if parsed.isEmpty {
            Text("See the GitHub release page for what’s new.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(parsed.enumerated()), id: \.offset) { index, item in
                    switch item {
                    case let .heading(text):
                        inlineText(text)
                            .font(.callout.weight(.semibold))
                            .padding(.top, index == 0 ? 0 : 4)
                    case let .bullet(text):
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("•")
                                .foregroundStyle(.secondary)
                            inlineText(text)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    case let .paragraph(text):
                        inlineText(text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func inlineText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: source, options: options) {
            return Text(attributed)
        }
        return Text(source)
    }
}

// MARK: - Settings Updates Tab

struct UpdateSettingsView: View {
    @AppStorage(Preferences.Key.automaticallyCheckForUpdates) private var autoCheck = true

    var body: some View {
        let controller = UpdateController.shared
        let isChecking: Bool = {
            if case .checking = controller.state { return true }
            return false
        }()

        Form {
            Toggle(isOn: $autoCheck) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatically check for updates")
                    Text("Checks GitHub Releases for new Mac builds. No project data is sent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Version \(controller.currentVersionString) (build \(controller.currentBuildString))")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    Text(lastCheckedSummary(controller.lastCheckedDate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let release = controller.availableRelease {
                        Text("Version \(release.version.description) available")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.14), in: Capsule())
                            .padding(.top, 2)
                    }
                }
                Spacer()
                if controller.availableRelease != nil {
                    Button("View Update…") {
                        wireUpdater()
                        controller.showWindow()
                    }
                    .buttonStyle(.glassProminent)
                } else {
                    Button {
                        wireUpdater()
                        controller.checkManually()
                    } label: {
                        HStack(spacing: 6) {
                            if isChecking {
                                ProgressView().controlSize(.small)
                            }
                            Text(isChecking ? "Checking…" : "Check Now")
                        }
                    }
                    .disabled(isChecking)
                }
            }
            .padding(.vertical, 2)
        }
        .formStyle(.grouped)
    }

    private func lastCheckedSummary(_ date: Date?) -> String {
        guard let date else { return "Never checked" }
        return "Last checked \(date.formatted(.relative(presentation: .named)))"
    }
}

// MARK: - Welcome Window Update Banner

struct WelcomeUpdateBanner: View {
    var body: some View {
        let controller = UpdateController.shared
        if let release = controller.bannerRelease {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                    .imageScale(.large)
                Text("Open-SCRL \(release.version.description) is available")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Update") {
                    wireUpdater()
                    controller.showWindow()
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                Button {
                    controller.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
