import CryptoKit
import Foundation

/// Semantic major.minor.patch version for Open-SCRL Mac releases.
struct AppVersion: Comparable, Hashable, CustomStringConvertible, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `"0.8.0"`, `"v0.8.0"`, or `"macos-v0.8.0"`. Rejects pre-release suffixes and invalid strings.
    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("macos-v") {
            text.removeFirst("macos-v".count)
        } else if text.hasPrefix("v") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }

        var nums: [Int] = []
        nums.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(part), value >= 0 else {
                return nil
            }
            nums.append(value)
        }
        self.major = nums[0]
        self.minor = nums[1]
        self.patch = nums[2]
    }

    var description: String {
        "\(major).\(minor).\(patch)"
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Asset entry returned by the GitHub Releases API.
struct GitHubReleaseAsset: Decodable, Equatable, Hashable, Sendable {
    let name: String
    let browserDownloadURL: URL
    let size: Int64
    let contentType: String?

    init(name: String, browserDownloadURL: URL, size: Int64, contentType: String? = nil) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
        self.contentType = contentType
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
        case contentType = "content_type"
    }
}

/// Release entry returned by `/repos/HeyPortal/open-scrl/releases`.
struct GitHubRelease: Decodable, Equatable, Hashable, Sendable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let assets: [GitHubReleaseAsset]

    init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        htmlURL: URL,
        draft: Bool = false,
        prerelease: Bool = false,
        publishedAt: Date? = nil,
        assets: [GitHubReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

/// Verified candidate Mac update parsed from GitHub Releases.
struct UpdateRelease: Equatable, Hashable, Sendable {
    let version: AppVersion
    let tagName: String
    let title: String
    let releaseNotes: String
    let htmlURL: URL
    let publishedAt: Date?
    let dmgURL: URL
    let dmgFileName: String
    let dmgSize: Int64
    let checksumsURL: URL
}

enum UpdateVerifyStage: Equatable, Sendable {
    case checksum
    case extracting
    case validating
}

enum InstallEligibility: Equatable, Sendable {
    case inPlaceReplaceable
    case openDMGFallback(reason: String)
}

enum UpdateCore {
    static let defaultFeedURL = URL(string: "https://api.github.com/repos/HeyPortal/open-scrl/releases?per_page=20")!
    static let releasesPageURL = URL(string: "https://github.com/HeyPortal/open-scrl/releases")!
    static let defaultCheckInterval: TimeInterval = 24 * 60 * 60
    static let releaseBundleIdentifier = "com.heyportal.OpenSCRL"
    static let devBundleIdentifier = "com.heyportal.OpenSCRL.dev"

    static let allowedGitHubHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "api.github.com",
    ]

    /// Returns `true` only when the running bundle is not the production release app, so
    /// `SCRL_UPDATE_*` test environment overrides can never redirect or weaken a release build.
    static func allowsTestOverrides(bundleIdentifier: String?) -> Bool {
        bundleIdentifier != releaseBundleIdentifier
    }

    /// Returns `true` when `name` is a single safe path component with no separators or traversal segments.
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    /// Returns a JSONDecoder configured to decode GitHub ISO-8601 timestamps with or without fractional seconds.
    static func makeGitHubJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(string)"
            )
        }
        return decoder
    }

    /// Validates that a feed, release page, or asset download URL uses HTTPS on an allowed GitHub host
    /// (or local HTTP on `127.0.0.1` / `localhost` when explicitly enabled for local test feeds).
    static func isAllowedDownloadURL(_ url: URL, allowLocalHTTP: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return false
        }
        if scheme == "https" {
            if allowedGitHubHosts.contains(host) {
                return true
            }
            return allowLocalHTTP && (host == "127.0.0.1" || host == "localhost")
        }
        if scheme == "http" {
            return allowLocalHTTP && (host == "127.0.0.1" || host == "localhost")
        }
        return false
    }

    /// Picks the highest valid Mac release strictly newer than `currentVersion`.
    static func selectLatestMacRelease(
        from releases: [GitHubRelease],
        currentVersion: AppVersion,
        allowLocalHTTP: Bool = false
    ) -> UpdateRelease? {
        var best: UpdateRelease?

        for release in releases {
            guard !release.draft, !release.prerelease else { continue }
            guard release.tagName.hasPrefix("macos-v") else { continue }
            guard let version = AppVersion(release.tagName) else { continue }
            guard isAllowedDownloadURL(release.htmlURL, allowLocalHTTP: allowLocalHTTP) else { continue }

            guard let checksumsAsset = release.assets.first(where: { $0.name == "SHA256SUMS.txt" }) else {
                continue
            }

            let expectedDMGName = "Open-SCRL-\(version.description).dmg"
            let dmgAsset: GitHubReleaseAsset?
            if let exact = release.assets.first(where: { $0.name == expectedDMGName }) {
                dmgAsset = exact
            } else {
                let dmgs = release.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
                dmgAsset = dmgs.count == 1 ? dmgs[0] : nil
            }

            guard let dmg = dmgAsset, isSafeFileName(dmg.name) else { continue }
            guard isAllowedDownloadURL(dmg.browserDownloadURL, allowLocalHTTP: allowLocalHTTP) else { continue }
            guard isAllowedDownloadURL(checksumsAsset.browserDownloadURL, allowLocalHTTP: allowLocalHTTP) else { continue }

            let trimmedName = release.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = trimmedName.isEmpty ? "Open-SCRL \(version.description)" : trimmedName
            let notes = extractWhatsNew(from: release.body ?? "")

            let candidate = UpdateRelease(
                version: version,
                tagName: release.tagName,
                title: title,
                releaseNotes: notes,
                htmlURL: release.htmlURL,
                publishedAt: release.publishedAt,
                dmgURL: dmg.browserDownloadURL,
                dmgFileName: dmg.name,
                dmgSize: dmg.size,
                checksumsURL: checksumsAsset.browserDownloadURL
            )

            if let currentBest = best {
                if candidate.version > currentBest.version {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        guard let selected = best, selected.version > currentVersion else {
            return nil
        }
        return selected
    }

    /// Extracts the `## What's new` section up to the next `## ` heading, stripping release boilerplate.
    static func extractWhatsNew(from body: String) -> String {
        let normalized = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        func isLevelTwoHeading(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("## ") && !trimmed.hasPrefix("### ")
        }

        func headingTitle(_ line: String) -> String {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("## ") else { return "" }
            return String(trimmed.dropFirst(3))
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\u{2019}", with: "'")
                .lowercased()
        }

        if let startIdx = lines.firstIndex(where: { isLevelTwoHeading($0) && headingTitle($0) == "what's new" }) {
            var extracted: [String] = []
            for idx in (startIdx + 1)..<lines.count {
                if isLevelTwoHeading(lines[idx]) {
                    break
                }
                extracted.append(lines[idx])
            }
            let result = extracted.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !result.isEmpty {
                return result
            }
        }

        // Fallback when `## What's new` isn't present: keep body minus known boilerplate sections.
        let strippedHeadings: Set<String> = [
            "download and install",
            "verify your download",
            "changelog and source",
        ]
        var kept: [String] = []
        var skipping = false
        for line in lines {
            if isLevelTwoHeading(line) {
                skipping = strippedHeadings.contains(headingTitle(line))
            }
            if !skipping {
                kept.append(line)
            }
        }
        let cleaned = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return cleaned
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses a `shasum -a 256` file (`<64-hex>  <filename>` or `<64-hex> *<filename>`) and returns
    /// the lowercased 64-character hex digest for `filename`, or `nil` if absent or malformed.
    static func parseSHA256Sums(_ text: String, matching filename: String) -> String? {
        guard !filename.isEmpty else { return nil }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            guard let sepIndex = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                continue
            }
            let hashPart = line[..<sepIndex]
            guard hashPart.count == 64, hashPart.allSatisfy(isASCIIHexDigit) else {
                continue
            }

            var rest = line[sepIndex...].drop(while: { $0 == " " || $0 == "\t" })
            if rest.first == "*" {
                rest = rest.dropFirst()
            }
            let candidateName = String(rest).trimmingCharacters(in: .whitespaces)
            if candidateName == filename {
                return String(hashPart).lowercased()
            }
        }
        return nil
    }

    private static func isASCIIHexDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else {
            return false
        }
        switch scalar.value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66:
            return true
        default:
            return false
        }
    }

    /// Computes a streaming SHA-256 hex digest in 1 MiB chunks using CryptoKit.
    static func computeSHA256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1_048_576
        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Checks whether `current` macOS version satisfies an `LSMinimumSystemVersion` string such as `"27.0"`.
    static func isMinimumSystemVersionSatisfied(_ minVersion: String, current: OperatingSystemVersion) -> Bool {
        let trimmed = minVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }

        var nums = [0, 0, 0]
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(part), value >= 0 else {
                return false
            }
            nums[index] = value
        }

        let currentTuple = (current.majorVersion, current.minorVersion, current.patchVersion)
        let requiredTuple = (nums[0], nums[1], nums[2])
        return currentTuple >= requiredTuple
    }

    /// Determines whether the currently running bundle can be atomically replaced in place.
    static func checkInstallEligibility(
        bundleURL: URL,
        bundleIdentifier: String,
        fileManager: FileManager = .default,
        allowDevInstall: Bool = false
    ) -> InstallEligibility {
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return .openDMGFallback(reason: "Open-SCRL isn\u{2019}t running from an application bundle.")
        }

        if bundleIdentifier == devBundleIdentifier && !allowDevInstall {
            return .openDMGFallback(reason: "Development builds aren\u{2019}t replaced automatically.")
        }

        let standardizedPath = bundleURL.standardizedFileURL.path
        if standardizedPath.contains("/AppTranslocation/") {
            return .openDMGFallback(
                reason: "Open-SCRL is running from a temporary macOS security location. Move it to Applications to enable automatic updates."
            )
        }

        let parentURL = bundleURL.deletingLastPathComponent()
        let bundleReadOnly = (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        let parentReadOnly = (try? parentURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        if bundleReadOnly || parentReadOnly {
            return .openDMGFallback(reason: "Open-SCRL is running from a read-only volume, such as a disk image.")
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: parentURL.path, isDirectory: &isDir),
              isDir.boolValue,
              fileManager.isWritableFile(atPath: parentURL.path) else {
            let folderName = parentURL.lastPathComponent.isEmpty ? "its current folder" : parentURL.lastPathComponent
            return .openDMGFallback(reason: "Open-SCRL doesn\u{2019}t have permission to replace apps in \(folderName).")
        }

        return .inPlaceReplaceable
    }

    /// Determines whether an automatic background update check should run now.
    static func shouldRunAutomaticCheck(
        enabled: Bool,
        lastChecked: Date?,
        now: Date = Date(),
        interval: TimeInterval = defaultCheckInterval,
        disabledByEnv: Bool = false
    ) -> Bool {
        guard enabled, !disabledByEnv else { return false }
        guard let lastChecked else { return true }
        return now.timeIntervalSince(lastChecked) >= interval
    }

    /// Fixed shell script that swaps the staged `.app` into place after the current app PID exits
    /// and relaunches it. All paths are supplied strictly via positional arguments `$1..$5`:
    ///   `$1` = PID to wait for
    ///   `$2` = current `.app` bundle path
    ///   `$3` = staged `.app` bundle path
    ///   `$4` = staging root directory to clean up
    ///   `$5` = temporary backup `.app` path on the same volume
    static func replaceAndRelaunchShellScript() -> String {
        #"""
        trap '' HUP
        set -u
        pid="$1"
        current_app="$2"
        staged_app="$3"
        staging_root="$4"
        backup_app="$5"

        waited=0
        while [ "$waited" -lt 300 ]; do
            if ! /bin/kill -0 "$pid" 2>/dev/null; then
                break
            fi
            /bin/sleep 0.1
            waited=$((waited + 1))
        done

        if /bin/kill -0 "$pid" 2>/dev/null; then
            /bin/rm -rf "$staging_root" 2>/dev/null || true
            exit 1
        fi

        /bin/rm -rf "$backup_app" 2>/dev/null || true

        if ! /bin/mv "$current_app" "$backup_app"; then
            /bin/rm -rf "$staging_root" 2>/dev/null || true
            exit 1
        fi

        if ! /bin/mv "$staged_app" "$current_app"; then
            /bin/mv "$backup_app" "$current_app" 2>/dev/null || true
            /bin/rm -rf "$staging_root" 2>/dev/null || true
            exit 1
        fi

        /bin/rm -rf "$backup_app" 2>/dev/null || true
        /bin/rm -rf "$staging_root" 2>/dev/null || true

        if [ "${SCRL_UPDATE_SKIP_RELAUNCH:-}" != "1" ]; then
            /usr/bin/open "$current_app" >/dev/null 2>&1 || true
        fi
        """#
    }
}
