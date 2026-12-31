import AppKit
import CryptoKit
import Foundation
import Observation

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String, build: String)
    case available(UpdateRelease)
    case downloading(release: UpdateRelease, progress: Double?, bytesWritten: Int64, totalBytes: Int64)
    case verifying(release: UpdateRelease, stage: UpdateVerifyStage)
    case readyForManualInstall(release: UpdateRelease, dmgURL: URL, reason: String)
    case installing(release: UpdateRelease)
    case error(message: String, release: UpdateRelease?, canRetry: Bool)
}

@MainActor @Observable
final class UpdateController {
    static let shared = UpdateController()

    private(set) var state: UpdateState = .idle
    private(set) var availableRelease: UpdateRelease? = nil
    private(set) var lastCheckedDate: Date? = nil

    var onRequestShowWindow: (() -> Void)?
    var onRequestSafeQuit: (() -> Void)?

    @ObservationIgnored private var attemptID: UInt64 = 0
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var activeDownloadSession: URLSession?
    @ObservationIgnored private var activeDownloadDelegate: UpdateDownloadDelegate?
    @ObservationIgnored private var activeDownloadTask: URLSessionDownloadTask?
    @ObservationIgnored private var activeWorkDir: URL?
    @ObservationIgnored private var pendingInstall: PendingInstall?
    @ObservationIgnored private var willTerminateObserver: NSObjectProtocol?
    @ObservationIgnored private var launchCheckTimer: Timer?
    @ObservationIgnored private var periodicCheckTimer: Timer?
    @ObservationIgnored private var startedAutomaticChecks = false
    @ObservationIgnored private var currentCheckIsInteractive = false
    private var dismissedBannerVersion: AppVersion? = nil

    private struct PendingInstall {
        let release: UpdateRelease
        let currentApp: URL
        let stagedApp: URL
        let stagingRoot: URL
        let backupApp: URL
    }

    private enum UpdateError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }

    private init() {
        Preferences.register()
        lastCheckedDate = Preferences.lastUpdateCheckDate
    }

    var bannerRelease: UpdateRelease? {
        guard let release = availableRelease, dismissedBannerVersion != release.version else {
            return nil
        }
        switch state {
        case .downloading, .verifying, .installing, .readyForManualInstall:
            return nil
        default:
            return release
        }
    }

    var currentVersionString: String {
        if allowsTestEnvOverrides,
           customFeedURL != nil,
           let override = envValue("SCRL_UPDATE_CURRENT_VERSION"),
           !override.isEmpty {
            return override
        }
        return (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    var currentBuildString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
    }

    var isInstalling: Bool {
        if case .installing = state { return true }
        return false
    }

    // MARK: - Public actions

    func startAutomaticChecksIfNeeded() {
        guard !startedAutomaticChecks else { return }
        startedAutomaticChecks = true
        Preferences.register()
        lastCheckedDate = Preferences.lastUpdateCheckDate

        guard !isDisabledByEnv else { return }

        launchCheckTimer?.invalidate()
        launchCheckTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.checkInBackground(force: false)
            }
        }

        periodicCheckTimer?.invalidate()
        periodicCheckTimer = Timer.scheduledTimer(
            withTimeInterval: UpdateCore.defaultCheckInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.checkInBackground(force: false)
            }
        }
    }

    func checkManually() {
        onRequestShowWindow?()

        switch state {
        case .downloading, .verifying, .installing:
            return
        case .checking:
            currentCheckIsInteractive = true
            return
        default:
            break
        }

        startCheck(interactive: true)
    }

    func checkInBackground(force: Bool = false) {
        switch state {
        case .checking, .downloading, .verifying, .installing, .readyForManualInstall:
            return
        default:
            break
        }

        if !force {
            guard UpdateCore.shouldRunAutomaticCheck(
                enabled: Preferences.automaticallyCheckForUpdates,
                lastChecked: Preferences.lastUpdateCheckDate,
                disabledByEnv: isDisabledByEnv
            ) else {
                return
            }
        }

        startCheck(interactive: false)
    }

    func showWindow() {
        if case .idle = state, let release = availableRelease {
            state = .available(release)
        }
        onRequestShowWindow?()
    }

    func dismissBanner() {
        dismissedBannerVersion = availableRelease?.version
    }

    func remindLater() {
        dismissedBannerVersion = availableRelease?.version
    }

    func skipCurrentUpdate() {
        let target: UpdateRelease? = availableRelease ?? {
            switch state {
            case .available(let release): return release
            case .error(_, let release, _): return release
            default: return nil
            }
        }()

        if let target {
            Preferences.skippedUpdateVersion = target.version.description
            dismissedBannerVersion = target.version
        }
        availableRelease = nil
        state = .idle
    }

    func downloadAndInstall(_ release: UpdateRelease) {
        switch state {
        case .downloading, .verifying, .installing:
            return
        default:
            break
        }

        if StudioModel.open.values.contains(where: { $0.export.isExporting }) {
            state = .error(
                message: "Finish or cancel the active export before installing the update.",
                release: release,
                canRetry: true
            )
            return
        }

        cancelActiveOperations()
        disarmPendingInstall(cleanup: true)

        let myAttempt = attemptID
        availableRelease = release
        state = .downloading(
            release: release,
            progress: nil,
            bytesWritten: 0,
            totalBytes: release.dmgSize
        )

        let allowLocalHTTP = (customFeedURL != nil)
        let expectedBundleID = self.expectedBundleIdentifier
        let allowDevInstall = self.allowDevInstall
        let currentBundleURL = Bundle.main.bundleURL
        let currentBundleID = Bundle.main.bundleIdentifier ?? ""
        let userAgent = self.userAgent

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runDownloadAndInstall(
                release: release,
                attempt: myAttempt,
                allowLocalHTTP: allowLocalHTTP,
                expectedBundleID: expectedBundleID,
                allowDevInstall: allowDevInstall,
                currentBundleURL: currentBundleURL,
                currentBundleID: currentBundleID,
                userAgent: userAgent
            )
        }
    }

    func cancelDownload() {
        let releaseToRestore: UpdateRelease? = {
            switch state {
            case .downloading(let release, _, _, _): return release
            case .verifying(let release, _): return release
            case .installing(let release): return release
            default: return availableRelease
            }
        }()

        cancelActiveOperations()
        disarmPendingInstall(cleanup: true)

        if let releaseToRestore {
            availableRelease = releaseToRestore
            state = .available(releaseToRestore)
        } else {
            state = .idle
        }
    }

    func openVerifiedDMG(_ dmgURL: URL) {
        NSWorkspace.shared.open(dmgURL)
    }

    func revealVerifiedDMG(_ dmgURL: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
    }

    func openReleasesPage(_ url: URL? = nil) {
        NSWorkspace.shared.open(url ?? UpdateCore.releasesPageURL)
    }

    func handleQuitCancelled() {
        let releaseFromPending = pendingInstall?.release
        disarmPendingInstall(cleanup: true)

        if let release = releaseFromPending {
            availableRelease = release
            state = .available(release)
        } else if case .installing(let release) = state {
            availableRelease = release
            state = .available(release)
        }
    }

    // MARK: - Feed check

    private func startCheck(interactive: Bool) {
        cancelActiveOperations()
        let myAttempt = attemptID
        currentCheckIsInteractive = interactive
        state = .checking

        let feedURL = customFeedURL ?? UpdateCore.defaultFeedURL
        let allowLocalHTTP = (customFeedURL != nil)
        let currentVersionText = currentVersionString
        let currentBuildText = currentBuildString
        let userAgent = self.userAgent

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard UpdateCore.isAllowedDownloadURL(feedURL, allowLocalHTTP: allowLocalHTTP) else {
                    throw UpdateError.message("The update feed URL isn\u{2019}t allowed.")
                }

                let releases = try await Self.fetchReleases(
                    from: feedURL,
                    allowLocalHTTP: allowLocalHTTP,
                    userAgent: userAgent
                )

                guard self.attemptID == myAttempt, !Task.isCancelled else { return }

                let now = Date()
                Preferences.lastUpdateCheckDate = now
                self.lastCheckedDate = now

                let currentVersion = AppVersion(currentVersionText) ?? AppVersion(major: 0, minor: 0, patch: 0)
                let latest = UpdateCore.selectLatestMacRelease(
                    from: releases,
                    currentVersion: currentVersion,
                    allowLocalHTTP: allowLocalHTTP
                )

                let isInteractive = self.currentCheckIsInteractive
                if let latest {
                    let skipped = Preferences.skippedUpdateVersion
                    if !isInteractive && !skipped.isEmpty && skipped == latest.version.description {
                        self.availableRelease = nil
                        self.state = .idle
                    } else {
                        self.availableRelease = latest
                        self.state = .available(latest)
                    }
                } else {
                    self.availableRelease = nil
                    if isInteractive {
                        self.state = .upToDate(currentVersion: currentVersionText, build: currentBuildText)
                    } else {
                        self.state = .idle
                    }
                }
            } catch is CancellationError {
                guard self.attemptID == myAttempt else { return }
                self.state = .idle
            } catch {
                guard self.attemptID == myAttempt else { return }
                if self.currentCheckIsInteractive {
                    self.state = .error(
                        message: Self.friendlyErrorMessage(error),
                        release: nil,
                        canRetry: true
                    )
                } else {
                    self.state = .idle
                }
            }
        }
    }

    // MARK: - Download, verify, stage & install pipeline

    private func runDownloadAndInstall(
        release: UpdateRelease,
        attempt: UInt64,
        allowLocalHTTP: Bool,
        expectedBundleID: String,
        allowDevInstall: Bool,
        currentBundleURL: URL,
        currentBundleID: String,
        userAgent: String
    ) async {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenSCRL-Update-\(UUID().uuidString)", isDirectory: true)
        activeWorkDir = workDir
        defer { cleanupWorkDir(workDir) }

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            guard UpdateCore.isSafeFileName(release.dmgFileName) else {
                throw UpdateError.message("The release disk image filename isn\u{2019}t valid.")
            }

            guard UpdateCore.isAllowedDownloadURL(release.checksumsURL, allowLocalHTTP: allowLocalHTTP),
                  UpdateCore.isAllowedDownloadURL(release.dmgURL, allowLocalHTTP: allowLocalHTTP) else {
                throw UpdateError.message("The update download URL isn\u{2019}t from a trusted GitHub host.")
            }

            // 1. Download SHA256SUMS.txt
            let checksumsData = try await Self.fetchData(
                from: release.checksumsURL,
                allowLocalHTTP: allowLocalHTTP,
                userAgent: userAgent
            )
            guard attemptID == attempt, !Task.isCancelled else { return }

            guard let checksumsText = String(data: checksumsData, encoding: .utf8),
                  let expectedHash = UpdateCore.parseSHA256Sums(checksumsText, matching: release.dmgFileName) else {
                throw UpdateError.message("The release checksums file didn\u{2019}t include an entry for \(release.dmgFileName).")
            }

            // 2. Download DMG with live byte progress
            let dmgDestURL = workDir.appendingPathComponent(release.dmgFileName)
            try await downloadFile(
                from: release.dmgURL,
                to: dmgDestURL,
                expectedSize: release.dmgSize,
                allowLocalHTTP: allowLocalHTTP,
                userAgent: userAgent,
                attempt: attempt
            ) { [weak self] written, total in
                Task { @MainActor [weak self] in
                    guard let self, self.attemptID == attempt else { return }
                    let effectiveTotal = total > 0 ? total : release.dmgSize
                    let progress: Double? = effectiveTotal > 0
                        ? min(max(Double(written) / Double(effectiveTotal), 0), 1)
                        : nil
                    self.state = .downloading(
                        release: release,
                        progress: progress,
                        bytesWritten: written,
                        totalBytes: effectiveTotal
                    )
                }
            }
            guard attemptID == attempt, !Task.isCancelled else { return }

            // 3. Verify SHA-256
            state = .verifying(release: release, stage: .checksum)
            let actualHash = try await Self.runOffMainActor {
                try UpdateCore.computeSHA256(fileURL: dmgDestURL)
            }
            guard attemptID == attempt, !Task.isCancelled else { return }

            guard actualHash == expectedHash else {
                try? FileManager.default.removeItem(at: dmgDestURL)
                throw UpdateError.message("The downloaded update failed SHA-256 verification and was deleted.")
            }

            // 4. Mount DMG, validate app bundle, and either stage in-place replacement or copy DMG to Downloads
            state = .verifying(release: release, stage: .extracting)

            let eligibility = UpdateCore.checkInstallEligibility(
                bundleURL: currentBundleURL,
                bundleIdentifier: currentBundleID,
                allowDevInstall: allowDevInstall
            )

            let onEnterValidating: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.attemptID == attempt else { return }
                    self.state = .verifying(release: release, stage: .validating)
                }
            }

            let outcome: PreparedInstallOutcome = try await Self.runOffMainActor {
                try Self.mountValidateAndPrepare(
                    dmgURL: dmgDestURL,
                    release: release,
                    expectedBundleID: expectedBundleID,
                    currentBundleURL: currentBundleURL,
                    eligibility: eligibility,
                    onEnterValidating: onEnterValidating
                )
            }

            guard attemptID == attempt, !Task.isCancelled else {
                switch outcome {
                case .staged(let staged):
                    try? FileManager.default.removeItem(at: staged.stagingRoot)
                case .manualDMG(let destURL, _):
                    try? FileManager.default.removeItem(at: destURL)
                }
                return
            }

            switch outcome {
            case .staged(let staged):
                if StudioModel.open.values.contains(where: { $0.export.isExporting }) {
                    try? FileManager.default.removeItem(at: staged.stagingRoot)
                    state = .error(
                        message: "Finish or cancel the active export before installing the update.",
                        release: release,
                        canRetry: true
                    )
                    return
                }

                pendingInstall = PendingInstall(
                    release: release,
                    currentApp: currentBundleURL,
                    stagedApp: staged.stagedApp,
                    stagingRoot: staged.stagingRoot,
                    backupApp: staged.backupApp
                )
                installWillTerminateObserverIfNeeded()
                state = .installing(release: release)

                if let onRequestSafeQuit {
                    onRequestSafeQuit()
                } else {
                    NSApp.terminate(nil)
                }

            case .manualDMG(let destURL, let reason):
                state = .readyForManualInstall(release: release, dmgURL: destURL, reason: reason)
            }
        } catch is CancellationError {
            guard attemptID == attempt else { return }
            state = .available(release)
        } catch {
            guard attemptID == attempt else { return }
            state = .error(
                message: Self.friendlyErrorMessage(error),
                release: release,
                canRetry: true
            )
        }
    }

    private struct StagedReplacement: Sendable {
        let stagedApp: URL
        let stagingRoot: URL
        let backupApp: URL
    }

    private enum PreparedInstallOutcome: Sendable {
        case staged(StagedReplacement)
        case manualDMG(URL, String)
    }

    private nonisolated static func mountValidateAndPrepare(
        dmgURL: URL,
        release: UpdateRelease,
        expectedBundleID: String,
        currentBundleURL: URL,
        eligibility: InstallEligibility,
        onEnterValidating: @escaping @Sendable () -> Void
    ) throws -> PreparedInstallOutcome {
        let attachResult = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path]
        )
        guard attachResult.status == 0 else {
            throw UpdateError.message("Couldn\u{2019}t mount the downloaded disk image.")
        }

        guard let mountPoint = parseMountPoint(from: attachResult.stdout) else {
            throw UpdateError.message("Couldn\u{2019}t find the mounted update volume.")
        }

        defer {
            let detach = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", "-quiet", mountPoint])
            if detach?.status != 0 {
                _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", "-force", "-quiet", mountPoint])
            }
        }

        try Task.checkCancellation()

        let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        guard let mountedAppURL = locateAppBundle(in: mountURL, expectedBundleID: expectedBundleID) else {
            throw UpdateError.message("The disk image doesn\u{2019}t contain Open-SCRL.app.")
        }

        onEnterValidating()
        try Task.checkCancellation()

        try validateAppBundle(
            at: mountedAppURL,
            expectedBundleID: expectedBundleID,
            expectedVersion: release.version.description
        )

        try Task.checkCancellation()

        switch eligibility {
        case .inPlaceReplaceable:
            let parentDir = currentBundleURL.deletingLastPathComponent()
            let stagingRoot = parentDir.appendingPathComponent(
                ".OpenSCRL-update-\(UUID().uuidString)",
                isDirectory: true
            )
            let stagedApp = stagingRoot.appendingPathComponent(
                currentBundleURL.lastPathComponent,
                isDirectory: true
            )
            let backupApp = stagingRoot.appendingPathComponent(
                "Backup-\(currentBundleURL.lastPathComponent)",
                isDirectory: true
            )

            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            do {
                let ditto = try runProcess(
                    "/usr/bin/ditto",
                    arguments: [mountedAppURL.path, stagedApp.path]
                )
                guard ditto.status == 0 else {
                    throw UpdateError.message("Couldn\u{2019}t prepare the updated application.")
                }
            } catch {
                try? FileManager.default.removeItem(at: stagingRoot)
                throw error
            }

            return .staged(StagedReplacement(
                stagedApp: stagedApp,
                stagingRoot: stagingRoot,
                backupApp: backupApp
            ))

        case .openDMGFallback(let reason):
            let destDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let destURL = uniqueDestinationURL(in: destDir, fileName: release.dmgFileName)
            try FileManager.default.copyItem(at: dmgURL, to: destURL)
            return .manualDMG(destURL, reason)
        }
    }

    private nonisolated static func parseMountPoint(from plistData: Data) -> String? {
        guard let root = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entities = root["system-entities"] as? [[String: Any]] else {
            return nil
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                return mountPoint
            }
        }
        return nil
    }

    private nonisolated static func runOffMainActor<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated static func isContainedAppDirectory(_ candidate: URL, inside mountRootPath: String) -> Bool {
        guard let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              values.isSymbolicLink == false,
              values.isDirectory == true else {
            return false
        }
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = mountRootPath.hasSuffix("/") ? mountRootPath : mountRootPath + "/"
        return resolvedCandidate.hasPrefix(prefix)
    }

    private nonisolated static func locateAppBundle(in mountURL: URL, expectedBundleID: String) -> URL? {
        let mountRootPath = mountURL.resolvingSymlinksInPath().standardizedFileURL.path
        let standard = mountURL.appendingPathComponent("Open-SCRL.app", isDirectory: true)
        if isContainedAppDirectory(standard, inside: mountRootPath) {
            return standard
        }
        guard expectedBundleID != UpdateCore.releaseBundleIdentifier else {
            return nil
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: mountURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let apps = contents.filter {
            $0.pathExtension.lowercased() == "app" && isContainedAppDirectory($0, inside: mountRootPath)
        }
        return apps.count == 1 ? apps[0] : nil
    }

    private nonisolated static func validateAppBundle(
        at appURL: URL,
        expectedBundleID: String,
        expectedVersion: String
    ) throws {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
            throw UpdateError.message("The downloaded application is missing its Info.plist.")
        }

        let bundleID = info["CFBundleIdentifier"] as? String ?? ""
        guard bundleID == expectedBundleID else {
            throw UpdateError.message("The downloaded application\u{2019}s bundle identifier didn\u{2019}t match Open-SCRL.")
        }

        let version = info["CFBundleShortVersionString"] as? String ?? ""
        guard version == expectedVersion else {
            throw UpdateError.message("The downloaded application version (\(version)) didn\u{2019}t match the expected release (\(expectedVersion)).")
        }

        if let minOS = info["LSMinimumSystemVersion"] as? String {
            let currentOS = ProcessInfo.processInfo.operatingSystemVersion
            guard UpdateCore.isMinimumSystemVersionSatisfied(minOS, current: currentOS) else {
                throw UpdateError.message("Open-SCRL \(expectedVersion) requires macOS \(minOS) or later.")
            }
        }

        let codesign = try runProcess(
            "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        guard codesign.status == 0 else {
            throw UpdateError.message("The downloaded application failed code signature verification.")
        }
    }

    private nonisolated static func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let baseURL = directory.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: baseURL.path) else { return baseURL }

        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        for n in 2...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let fallbackName = ext.isEmpty ? "\(stem)-\(UUID().uuidString)" : "\(stem)-\(UUID().uuidString).\(ext)"
        return directory.appendingPathComponent(fallbackName)
    }

    // MARK: - Termination handoff

    private func installWillTerminateObserverIfNeeded() {
        guard willTerminateObserver == nil else { return }
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.launchPendingReplacementOnTerminate()
            }
        }
    }

    private func launchPendingReplacementOnTerminate() {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil

        guard FileManager.default.fileExists(atPath: pending.stagedApp.path) else {
            try? FileManager.default.removeItem(at: pending.stagingRoot)
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            UpdateCore.replaceAndRelaunchShellScript(),
            "_",
            String(ProcessInfo.processInfo.processIdentifier),
            pending.currentApp.path,
            pending.stagedApp.path,
            pending.stagingRoot.path,
            pending.backupApp.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func disarmPendingInstall(cleanup: Bool) {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil
        if cleanup {
            try? FileManager.default.removeItem(at: pending.stagingRoot)
        }
    }

    // MARK: - Networking helpers

    private nonisolated static func fetchReleases(
        from url: URL,
        allowLocalHTTP: Bool,
        userAgent: String
    ) async throws -> [GitHubRelease] {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data = try await fetchData(for: request, allowLocalHTTP: allowLocalHTTP)
        let decoder = UpdateCore.makeGitHubJSONDecoder()
        return try decoder.decode([GitHubRelease].self, from: data)
    }

    private nonisolated static func fetchData(
        from url: URL,
        allowLocalHTTP: Bool,
        userAgent: String
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return try await fetchData(for: request, allowLocalHTTP: allowLocalHTTP)
    }

    private nonisolated static func fetchData(
        for request: URLRequest,
        allowLocalHTTP: Bool
    ) async throws -> Data {
        let delegate = UpdateRedirectDelegate(allowLocalHTTP: allowLocalHTTP)
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.message("Received an unexpected server response.")
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw UpdateError.message("GitHub rate limit reached. Try again later or open the Releases page.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.message("Update server returned HTTP \(http.statusCode).")
        }
        return data
    }

    private func downloadFile(
        from url: URL,
        to destinationURL: URL,
        expectedSize: Int64,
        allowLocalHTTP: Bool,
        userAgent: String,
        attempt: UInt64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        var sessionForAttempt: URLSession?
        defer {
            sessionForAttempt?.finishTasksAndInvalidate()
            if attemptID == attempt {
                activeDownloadSession = nil
                activeDownloadDelegate = nil
                activeDownloadTask = nil
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let delegate = UpdateDownloadDelegate(
                destinationURL: destinationURL,
                fallbackTotalBytes: expectedSize,
                allowLocalHTTP: allowLocalHTTP,
                onProgress: onProgress,
                onCompletion: { result in
                    continuation.resume(with: result)
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: request)

            sessionForAttempt = session
            self.activeDownloadDelegate = delegate
            self.activeDownloadSession = session
            self.activeDownloadTask = task
            task.resume()
        }
    }

    // MARK: - Subprocess helper

    private nonisolated static func runProcess(
        _ executablePath: String,
        arguments: [String]
    ) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        try process.run()

        let group = DispatchGroup()
        let lock = NSLock()
        var outData = Data()
        var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
            lock.lock()
            outData = data
            lock.unlock()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
            lock.lock()
            errData = data
            lock.unlock()
            group.leave()
        }

        group.wait()
        process.waitUntilExit()
        return (process.terminationStatus, outData, errData)
    }

    // MARK: - Cleanup & Environment

    private func cancelActiveOperations() {
        attemptID &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        activeDownloadDelegate = nil
        if let dir = activeWorkDir {
            cleanupWorkDir(dir)
        }
    }

    private func cleanupWorkDir(_ dir: URL) {
        if activeWorkDir == dir {
            activeWorkDir = nil
        }
        try? FileManager.default.removeItem(at: dir)
    }

    private var isDisabledByEnv: Bool {
        envValue("SCRL_DISABLE_UPDATES") == "1"
    }

    private var allowsTestEnvOverrides: Bool {
        UpdateCore.allowsTestOverrides(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    private var customFeedURL: URL? {
        guard allowsTestEnvOverrides,
              let raw = envValue("SCRL_UPDATE_FEED_URL"),
              !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    private var expectedBundleIdentifier: String {
        if allowsTestEnvOverrides,
           customFeedURL != nil,
           let override = envValue("SCRL_UPDATE_EXPECTED_BUNDLE_ID"),
           !override.isEmpty {
            return override
        }
        return UpdateCore.releaseBundleIdentifier
    }

    private var allowDevInstall: Bool {
        allowsTestEnvOverrides && customFeedURL != nil && envValue("SCRL_UPDATE_ALLOW_DEV_INSTALL") == "1"
    }

    private var userAgent: String {
        "Open-SCRL/\(currentVersionString) (macOS)"
    }

    private func envValue(_ key: String) -> String? {
        ProcessInfo.processInfo.environment[key]
    }

    private nonisolated static func friendlyErrorMessage(_ error: Error) -> String {
        if let updateError = error as? UpdateError, let desc = updateError.errorDescription {
            return desc
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "You appear to be offline. Connect to the internet and try again."
            case NSURLErrorTimedOut:
                return "The update request timed out. Try again in a moment."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - URLSession delegates enforcing host allowlist and streaming progress

private final class UpdateRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allowLocalHTTP: Bool

    init(allowLocalHTTP: Bool) {
        self.allowLocalHTTP = allowLocalHTTP
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              UpdateCore.isAllowedDownloadURL(url, allowLocalHTTP: allowLocalHTTP) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let fallbackTotalBytes: Int64
    private let allowLocalHTTP: Bool
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var completion: ((Result<Void, Error>) -> Void)?

    init(
        destinationURL: URL,
        fallbackTotalBytes: Int64,
        allowLocalHTTP: Bool,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) {
        self.destinationURL = destinationURL
        self.fallbackTotalBytes = fallbackTotalBytes
        self.allowLocalHTTP = allowLocalHTTP
        self.onProgress = onProgress
        self.completion = onCompletion
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let handler = completion
        completion = nil
        lock.unlock()
        handler?(result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              UpdateCore.isAllowedDownloadURL(url, allowLocalHTTP: allowLocalHTTP) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackTotalBytes
        onProgress(totalBytesWritten, expected)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(NSError(
                domain: "OpenSCRLUpdater",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."]
            )))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(error))
            }
        } else {
            finish(.failure(NSError(
                domain: "OpenSCRLUpdater",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Download ended unexpectedly."]
            )))
        }
    }
}
