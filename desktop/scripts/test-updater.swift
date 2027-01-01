import CryptoKit
import Foundation

// Standalone unit & shell-script tests for `desktop/native/UpdaterCore.swift`.
// Compiled and run by `desktop/scripts/test-updater.sh`.

private var passed = 0
private var failed = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #filePath, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL (\(URL(fileURLWithPath: file).lastPathComponent):\(line)): \(message)\n", stderr)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #filePath, line: Int = #line) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        let prefix = message.isEmpty ? "" : "\(message): "
        fputs("FAIL (\(URL(fileURLWithPath: file).lastPathComponent):\(line)): \(prefix)expected \(expected), got \(actual)\n", stderr)
    }
}

// MARK: - 1. AppVersion

private func testAppVersion() {
    expectEqual(AppVersion("0.8.0"), AppVersion(major: 0, minor: 8, patch: 0))
    expectEqual(AppVersion("v0.8.0"), AppVersion(major: 0, minor: 8, patch: 0))
    expectEqual(AppVersion("macos-v0.8.0"), AppVersion(major: 0, minor: 8, patch: 0))
    expectEqual(AppVersion("  macos-v1.12.34 \n"), AppVersion(major: 1, minor: 12, patch: 34))
    expectEqual(AppVersion("0.0.0")?.description, "0.0.0")
    expectEqual(AppVersion("macos-v10.2.3")?.description, "10.2.3")

    // Ordering
    expect(AppVersion("0.7.0")! < AppVersion("0.8.0")!, "0.7.0 < 0.8.0")
    expect(AppVersion("0.8.0")! < AppVersion("0.8.1")!, "0.8.0 < 0.8.1")
    expect(AppVersion("0.9.0")! < AppVersion("0.10.0")!, "0.9.0 < 0.10.0")
    expect(AppVersion("0.99.99")! < AppVersion("1.0.0")!, "0.99.99 < 1.0.0")
    expect(!(AppVersion("0.8.0")! < AppVersion("0.8.0")!), "0.8.0 !< 0.8.0")

    // Rejections
    let invalid = [
        "",
        "   ",
        "0.8",
        "0.8.0.1",
        "0.8.0-rc.1",
        "v0.8.0-beta",
        "macos-v0.9.0-rc.1",
        "0.8.0+build12",
        "web-v0.8.0",
        "v-1.0.0",
        "0.-1.0",
        "0..1",
        "a.b.c",
        "0.8.0a",
        "macos-v",
        "v",
    ]
    for raw in invalid {
        expect(AppVersion(raw) == nil, "AppVersion should reject '\(raw)'")
    }
}

// MARK: - 2. selectLatestMacRelease & GitHub JSON decoding

private func makeRelease(
    tag: String,
    name: String? = nil,
    body: String? = "## What's new\n\n- Fixes",
    htmlURL: String = "https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.9.0",
    draft: Bool = false,
    prerelease: Bool = false,
    assets: [GitHubReleaseAsset]
) -> GitHubRelease {
    GitHubRelease(
        tagName: tag,
        name: name,
        body: body,
        htmlURL: URL(string: htmlURL)!,
        draft: draft,
        prerelease: prerelease,
        publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
        assets: assets
    )
}

private func makeValidAssets(version: String, host: String = "https://github.com") -> [GitHubReleaseAsset] {
    [
        GitHubReleaseAsset(
            name: "Open-SCRL-\(version).dmg",
            browserDownloadURL: URL(string: "\(host)/HeyPortal/open-scrl/releases/download/macos-v\(version)/Open-SCRL-\(version).dmg")!,
            size: 13_421_772
        ),
        GitHubReleaseAsset(
            name: "SHA256SUMS.txt",
            browserDownloadURL: URL(string: "\(host)/HeyPortal/open-scrl/releases/download/macos-v\(version)/SHA256SUMS.txt")!,
            size: 96
        ),
    ]
}

private func testSelectLatestMacRelease() throws {
    let current = AppVersion("0.8.0")!

    // Decode realistic GitHub API JSON payload
    let json = #"""
    [
      {
        "tag_name": "web-v9.9.9",
        "name": "Open-SCRL 9.9 for Web",
        "body": "## What's new\nWeb release",
        "html_url": "https://github.com/HeyPortal/open-scrl/releases/tag/web-v9.9.9",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-12-31T12:00:00Z",
        "assets": [
          {
            "name": "Open-SCRL-9.9.9.dmg",
            "browser_download_url": "https://github.com/HeyPortal/open-scrl/releases/download/web-v9.9.9/Open-SCRL-9.9.9.dmg",
            "size": 1000,
            "content_type": "application/octet-stream"
          },
          {
            "name": "SHA256SUMS.txt",
            "browser_download_url": "https://github.com/HeyPortal/open-scrl/releases/download/web-v9.9.9/SHA256SUMS.txt",
            "size": 100
          }
        ]
      },
      {
        "tag_name": "macos-v0.10.0",
        "name": "Open-SCRL for Mac 0.10.0",
        "body": "## What's new\n\n- Faster exports\n\n## Download and install\nDrag to Applications",
        "html_url": "https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.10.0",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-12-30T18:30:00.123Z",
        "assets": [
          {
            "name": "Open-SCRL-0.10.0.dmg",
            "browser_download_url": "https://objects.githubusercontent.com/Open-SCRL-0.10.0.dmg",
            "size": 14000000
          },
          {
            "name": "SHA256SUMS.txt",
            "browser_download_url": "https://release-assets.githubusercontent.com/SHA256SUMS.txt",
            "size": 90
          }
        ]
      },
      {
        "tag_name": "macos-v0.9.0",
        "name": "Open-SCRL for Mac 0.9.0",
        "body": "## What's new\n\n- Older update",
        "html_url": "https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.9.0",
        "draft": false,
        "prerelease": false,
        "published_at": "2026-12-29T18:30:00Z",
        "assets": [
          {
            "name": "Open-SCRL-0.9.0.dmg",
            "browser_download_url": "https://github.com/HeyPortal/open-scrl/releases/download/macos-v0.9.0/Open-SCRL-0.9.0.dmg",
            "size": 13000000
          },
          {
            "name": "SHA256SUMS.txt",
            "browser_download_url": "https://github.com/HeyPortal/open-scrl/releases/download/macos-v0.9.0/SHA256SUMS.txt",
            "size": 90
          }
        ]
      }
    ]
    """#

    let decoder = UpdateCore.makeGitHubJSONDecoder()
    let decoded = try decoder.decode([GitHubRelease].self, from: Data(json.utf8))
    expectEqual(decoded.count, 3, "Decoded 3 releases")
    expect(decoded[1].publishedAt != nil, "Decoded fractional ISO-8601 published_at")

    let selected = UpdateCore.selectLatestMacRelease(from: decoded, currentVersion: current)
    expectEqual(selected?.version, AppVersion("0.10.0"), "Should pick macos-v0.10.0 over 0.9.0 and skip web-v9.9.9")
    expectEqual(selected?.releaseNotes, "- Faster exports", "Should extract What's new")
    expectEqual(selected?.dmgFileName, "Open-SCRL-0.10.0.dmg")

    // Reversed order still picks highest semver
    let reversed = UpdateCore.selectLatestMacRelease(from: decoded.reversed(), currentVersion: current)
    expectEqual(reversed?.version, AppVersion("0.10.0"), "Order independent semver selection")

    // Returns nil when up-to-date or ahead
    expect(UpdateCore.selectLatestMacRelease(from: decoded, currentVersion: AppVersion("0.10.0")!) == nil, "Nil when equal")
    expect(UpdateCore.selectLatestMacRelease(from: decoded, currentVersion: AppVersion("0.11.0")!) == nil, "Nil when ahead")

    // Draft, prerelease, rc tag, missing SHA256SUMS, missing DMG, disallowed hosts are all filtered out
    let rejectedReleases: [GitHubRelease] = [
        makeRelease(tag: "macos-v0.9.0", draft: true, assets: makeValidAssets(version: "0.9.0")),
        makeRelease(tag: "macos-v0.9.1", prerelease: true, assets: makeValidAssets(version: "0.9.1")),
        makeRelease(tag: "macos-v0.9.2-rc.1", assets: makeValidAssets(version: "0.9.2")),
        makeRelease(tag: "macos-v0.9.3", assets: [makeValidAssets(version: "0.9.3")[0]]), // missing SHA256SUMS.txt
        makeRelease(tag: "macos-v0.9.4", assets: [makeValidAssets(version: "0.9.4")[1]]), // missing DMG
        makeRelease(tag: "macos-v0.9.5", assets: makeValidAssets(version: "0.9.5", host: "https://evil.example")),
        makeRelease(tag: "macos-v0.9.6", assets: makeValidAssets(version: "0.9.6", host: "http://github.com")),
        makeRelease(tag: "macos-v0.9.7", assets: [
            GitHubReleaseAsset(name: "a.dmg", browserDownloadURL: URL(string: "https://github.com/a.dmg")!, size: 10),
            GitHubReleaseAsset(name: "b.dmg", browserDownloadURL: URL(string: "https://github.com/b.dmg")!, size: 10),
            GitHubReleaseAsset(name: "SHA256SUMS.txt", browserDownloadURL: URL(string: "https://github.com/SHA256SUMS.txt")!, size: 10),
        ]),
    ]
    expect(UpdateCore.selectLatestMacRelease(from: rejectedReleases, currentVersion: current) == nil, "All invalid releases skipped")

    // Single differently named .dmg asset is accepted
    let singleCustomDMG = makeRelease(tag: "macos-v0.9.0", assets: [
        GitHubReleaseAsset(name: "OpenSCRL-Universal.dmg", browserDownloadURL: URL(string: "https://github.com/OpenSCRL-Universal.dmg")!, size: 42),
        GitHubReleaseAsset(name: "SHA256SUMS.txt", browserDownloadURL: URL(string: "https://github.com/SHA256SUMS.txt")!, size: 42),
    ])
    expectEqual(
        UpdateCore.selectLatestMacRelease(from: [singleCustomDMG], currentVersion: current)?.dmgFileName,
        "OpenSCRL-Universal.dmg",
        "Single fallback DMG accepted"
    )

    // Local HTTP host handling
    let localRelease = makeRelease(
        tag: "macos-v0.9.0",
        htmlURL: "http://127.0.0.1:8787/release",
        assets: makeValidAssets(version: "0.9.0", host: "http://127.0.0.1:8787")
    )
    expect(
        UpdateCore.selectLatestMacRelease(from: [localRelease], currentVersion: current, allowLocalHTTP: false) == nil,
        "Local HTTP rejected when allowLocalHTTP == false"
    )
    expectEqual(
        UpdateCore.selectLatestMacRelease(from: [localRelease], currentVersion: current, allowLocalHTTP: true)?.version,
        AppVersion("0.9.0"),
        "Local HTTP accepted when allowLocalHTTP == true"
    )

    // Non-local HTTP still rejected even when allowLocalHTTP == true
    let evilHTTPRelease = makeRelease(
        tag: "macos-v0.9.0",
        htmlURL: "http://evil.example/release",
        assets: makeValidAssets(version: "0.9.0", host: "http://evil.example")
    )
    expect(
        UpdateCore.selectLatestMacRelease(from: [evilHTTPRelease], currentVersion: current, allowLocalHTTP: true) == nil,
        "Non-local HTTP rejected even when allowLocalHTTP == true"
    )

    // Unsafe DMG filenames with path traversal or directory separators are rejected
    let unsafeNames = ["../../escaped.dmg", "dir/app.dmg", "dir\\app.dmg", "..", ".", ""]
    for badName in unsafeNames {
        expect(!UpdateCore.isSafeFileName(badName), "isSafeFileName should reject '\(badName)'")
    }
    expect(UpdateCore.isSafeFileName("Open-SCRL-0.9.0.dmg"), "isSafeFileName accepts normal DMG filename")

    for badDMGName in ["../../escaped.dmg", "dir/app.dmg", "sub\\app.dmg"] {
        let traversalRelease = makeRelease(tag: "macos-v0.9.0", assets: [
            GitHubReleaseAsset(
                name: badDMGName,
                browserDownloadURL: URL(string: "https://github.com/HeyPortal/open-scrl/releases/download/macos-v0.9.0/app.dmg")!,
                size: 100
            ),
            GitHubReleaseAsset(
                name: "SHA256SUMS.txt",
                browserDownloadURL: URL(string: "https://github.com/HeyPortal/open-scrl/releases/download/macos-v0.9.0/SHA256SUMS.txt")!,
                size: 90
            ),
        ])
        expect(
            UpdateCore.selectLatestMacRelease(from: [traversalRelease], currentVersion: current) == nil,
            "Unsafe DMG name '\(badDMGName)' should be rejected"
        )
    }

    // Test environment override gating: production bundle identifier must NEVER allow overrides
    expect(
        !UpdateCore.allowsTestOverrides(bundleIdentifier: UpdateCore.releaseBundleIdentifier),
        "Production release bundle must reject test overrides"
    )
    expect(
        UpdateCore.allowsTestOverrides(bundleIdentifier: UpdateCore.devBundleIdentifier),
        "Dev bundle allows test overrides"
    )
    expect(
        UpdateCore.allowsTestOverrides(bundleIdentifier: nil),
        "Unbundled test process allows test overrides"
    )
}

// MARK: - 3. extractWhatsNew

private func testExtractWhatsNew() {
    let realFormatBody = """
    ## What's new

    Show two photos through each other with Double Exposure, blend with better light and color.

    ### Double Exposure

    - Select two photos or videos and choose **Arrange ▸ Double Exposure**.
    - Switch any join between **Seam** and **Double Exposure**.

    ### Blends

    - **Match Light** brings the light and color of two photos together.

    ## Download and install

    Download `Open-SCRL-0.8.0.dmg`, open it, and drag Open-SCRL to Applications.

    ## Verify your download

    ```sh
    shasum -a 256 -c SHA256SUMS.txt
    ```

    ## Changelog and source

    [Changes since 0.7.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.7.0...macos-v0.8.0)
    """

    let extracted = UpdateCore.extractWhatsNew(from: realFormatBody)
    expect(extracted.contains("Show two photos through each other"), "Includes summary line")
    expect(extracted.contains("### Double Exposure"), "Preserves ### subheadings")
    expect(extracted.contains("**Match Light**"), "Preserves bullets")
    expect(!extracted.contains("Download and install"), "Strips Download and install")
    expect(!extracted.contains("Verify your download"), "Strips Verify your download")
    expect(!extracted.contains("Changelog and source"), "Strips Changelog and source")

    // Curly apostrophe + CRLF
    let curlyBody = "## What\u{2019}s new\r\n\r\n- Fix crash\r\n\r\n## Download and install\r\nDrag app"
    expectEqual(UpdateCore.extractWhatsNew(from: curlyBody), "- Fix crash", "Handles curly apostrophe and CRLF")

    // Fallback without What's new heading
    let plainBody = "  Bug fixes and stability improvements.  \n"
    expectEqual(UpdateCore.extractWhatsNew(from: plainBody), "Bug fixes and stability improvements.")

    // Fallback strips boilerplate sections when no What's new heading exists
    let noHeaderWithBoilerplate = "Summary text.\n\n## Download and install\nDrag to Applications\n\n## Verify your download\nshasum"
    expectEqual(UpdateCore.extractWhatsNew(from: noHeaderWithBoilerplate), "Summary text.")
}

// MARK: - 4. parseSHA256Sums & computeSHA256

private func testSHA256() throws {
    let validHash = "A1B2C3D4E5F60718293A4B5C6D7E8F90112233445566778899AABBCCDDEEFF00"
    let lowerHash = validHash.lowercased()
    let otherHash = "0000000000000000000000000000000000000000000000000000000000000000"

    let sums = """
    # SHA256 checksums
    \(otherHash)  Open-SCRL-0.9.0.dmg.sig
    \(validHash)  Open-SCRL-0.9.0.dmg
    """
    expectEqual(UpdateCore.parseSHA256Sums(sums, matching: "Open-SCRL-0.9.0.dmg"), lowerHash, "Two-space shasum line")

    let binaryModeSums = "\(validHash) *Open-SCRL-0.9.0.dmg\r\n"
    expectEqual(UpdateCore.parseSHA256Sums(binaryModeSums, matching: "Open-SCRL-0.9.0.dmg"), lowerHash, "Asterisk binary shasum line")

    expect(UpdateCore.parseSHA256Sums(sums, matching: "Open-SCRL-0.8.0.dmg") == nil, "Missing filename returns nil")
    expect(UpdateCore.parseSHA256Sums("short  Open-SCRL-0.9.0.dmg", matching: "Open-SCRL-0.9.0.dmg") == nil, "Short hash rejected")
    expect(UpdateCore.parseSHA256Sums(String(repeating: "z", count: 64) + "  Open-SCRL-0.9.0.dmg", matching: "Open-SCRL-0.9.0.dmg") == nil, "Non-hex rejected")

    // Streaming computeSHA256 over a >2 MiB file (exercises multiple 1 MiB chunks)
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("updater-sha-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let payload = Data((0..<(2_500_000)).map { UInt8($0 & 0xFF) })
    let expectedDigest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let fileURL = tmpDir.appendingPathComponent("Open-SCRL-0.9.0.dmg")
    try payload.write(to: fileURL)

    let computed = try UpdateCore.computeSHA256(fileURL: fileURL)
    expectEqual(computed, expectedDigest, "Streaming 1 MiB chunked SHA-256 matches one-shot CryptoKit digest")

    // Tamper 1 byte -> mismatch
    var tampered = payload
    tampered[1_500_000] ^= 0x01
    try tampered.write(to: fileURL)
    let tamperedHash = try UpdateCore.computeSHA256(fileURL: fileURL)
    expect(tamperedHash != expectedDigest, "Tampered byte changes SHA-256 digest")
}

// MARK: - 5. isMinimumSystemVersionSatisfied

private func testMinimumSystemVersion() {
    let os27_0_0 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
    let os27_0_1 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)
    let os26_9_9 = OperatingSystemVersion(majorVersion: 26, minorVersion: 9, patchVersion: 9)

    expect(UpdateCore.isMinimumSystemVersionSatisfied("27.0", current: os27_0_0), "27.0 on 27.0.0")
    expect(UpdateCore.isMinimumSystemVersionSatisfied("27.0", current: os27_0_1), "27.0 on 27.0.1")
    expect(UpdateCore.isMinimumSystemVersionSatisfied("27", current: os27_0_0), "27 on 27.0.0")
    expect(!UpdateCore.isMinimumSystemVersionSatisfied("27.0", current: os26_9_9), "27.0 not satisfied on 26.9.9")
    expect(!UpdateCore.isMinimumSystemVersionSatisfied("27.0.1", current: os27_0_0), "27.0.1 not satisfied on 27.0.0")
    expect(UpdateCore.isMinimumSystemVersionSatisfied("27.0.1", current: os27_0_1), "27.0.1 satisfied on 27.0.1")
    expect(!UpdateCore.isMinimumSystemVersionSatisfied("", current: os27_0_1), "Empty min version rejected")
    expect(!UpdateCore.isMinimumSystemVersionSatisfied("27.x", current: os27_0_1), "Malformed min version rejected")
    expect(!UpdateCore.isMinimumSystemVersionSatisfied("27.0.0.1", current: os27_0_1), "4-part min version rejected")
}

// MARK: - 6. checkInstallEligibility

private func testInstallEligibility() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("updater-elig-test-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? fm.removeItem(at: root)
    }

    let appURL = root.appendingPathComponent("Open-SCRL.app", isDirectory: true)
    try fm.createDirectory(at: appURL, withIntermediateDirectories: true)

    // Writable release app -> inPlaceReplaceable
    expectEqual(
        UpdateCore.checkInstallEligibility(bundleURL: appURL, bundleIdentifier: UpdateCore.releaseBundleIdentifier),
        .inPlaceReplaceable,
        "Writable release bundle is in-place replaceable"
    )

    // Non-.app path -> fallback
    let nonApp = root.appendingPathComponent("Open-SCRL")
    if case .openDMGFallback = UpdateCore.checkInstallEligibility(bundleURL: nonApp, bundleIdentifier: UpdateCore.releaseBundleIdentifier) {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL: Non-.app bundle should fall back to DMG\n", stderr)
    }

    // Dev bundle -> fallback unless allowDevInstall
    if case .openDMGFallback = UpdateCore.checkInstallEligibility(bundleURL: appURL, bundleIdentifier: UpdateCore.devBundleIdentifier) {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL: Dev bundle should fall back to DMG by default\n", stderr)
    }
    expectEqual(
        UpdateCore.checkInstallEligibility(
            bundleURL: appURL,
            bundleIdentifier: UpdateCore.devBundleIdentifier,
            allowDevInstall: true
        ),
        .inPlaceReplaceable,
        "Dev bundle allowed when allowDevInstall == true"
    )

    // App Translocation -> fallback
    let translocated = URL(fileURLWithPath: "/private/var/folders/xx/yy/T/AppTranslocation/12345678-ABCD/d/Open-SCRL.app")
    if case .openDMGFallback(let reason) = UpdateCore.checkInstallEligibility(bundleURL: translocated, bundleIdentifier: UpdateCore.releaseBundleIdentifier) {
        expect(reason.contains("Applications"), "Translocation reason mentions Applications")
    } else {
        failed += 1
        fputs("FAIL: AppTranslocation path should fall back to DMG\n", stderr)
    }

    // Unwritable parent directory -> fallback
    let lockedDir = root.appendingPathComponent("LockedApps", isDirectory: true)
    let lockedApp = lockedDir.appendingPathComponent("Open-SCRL.app", isDirectory: true)
    try fm.createDirectory(at: lockedApp, withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }

    if geteuid() != 0 {
        if case .openDMGFallback = UpdateCore.checkInstallEligibility(bundleURL: lockedApp, bundleIdentifier: UpdateCore.releaseBundleIdentifier) {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: Unwritable parent dir should fall back to DMG\n", stderr)
        }
    }

    // Sealed read-only system volume check (when present)
    let systemApp = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    if fm.fileExists(atPath: systemApp.path) {
        if case .openDMGFallback = UpdateCore.checkInstallEligibility(bundleURL: systemApp, bundleIdentifier: UpdateCore.releaseBundleIdentifier) {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: Read-only system volume app should fall back to DMG\n", stderr)
        }
    }
}

// MARK: - 7. shouldRunAutomaticCheck

private func testShouldRunAutomaticCheck() {
    expect(!UpdateCore.shouldRunAutomaticCheck(enabled: false), "Disabled pref returns false")
    expect(!UpdateCore.shouldRunAutomaticCheck(enabled: true, disabledByEnv: true), "Disabled by env returns false")
    expect(!UpdateCore.shouldRunAutomaticCheck(enabled: false, disabledByEnv: true), "Both disabled returns false")
    expect(UpdateCore.shouldRunAutomaticCheck(enabled: true), "Enabled pref returns true")
    expect(UpdateCore.shouldRunAutomaticCheck(enabled: true, disabledByEnv: false), "Enabled and not disabled by env returns true")
}

// MARK: - 8. replaceAndRelaunchShellScript end-to-end swap & rollback

private func testReplaceAndRelaunchScript() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("updater script test \(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    // 8a. Successful atomic swap (with spaces in path + real waiting PID)
    let appsDir = root.appendingPathComponent("My Apps", isDirectory: true)
    let currentApp = appsDir.appendingPathComponent("Open-SCRL.app", isDirectory: true)
    let stagingRoot = appsDir.appendingPathComponent(".OpenSCRL-update-happy", isDirectory: true)
    let stagedApp = stagingRoot.appendingPathComponent("Open-SCRL.app", isDirectory: true)
    let backupApp = stagingRoot.appendingPathComponent("Backup-Open-SCRL.app", isDirectory: true)

    try fm.createDirectory(at: currentApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try fm.createDirectory(at: stagedApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try "0.8.0".write(to: currentApp.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)
    try "0.9.0".write(to: stagedApp.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)

    let dummyApp = Process()
    dummyApp.executableURL = URL(fileURLWithPath: "/bin/sleep")
    dummyApp.arguments = ["0.25"]
    try dummyApp.run()
    let dummyPID = dummyApp.processIdentifier

    let swapProc = Process()
    swapProc.executableURL = URL(fileURLWithPath: "/bin/sh")
    swapProc.arguments = [
        "-c",
        UpdateCore.replaceAndRelaunchShellScript(),
        "_",
        String(dummyPID),
        currentApp.path,
        stagedApp.path,
        stagingRoot.path,
        backupApp.path,
    ]
    var env = ProcessInfo.processInfo.environment
    env["SCRL_UPDATE_SKIP_RELAUNCH"] = "1"
    swapProc.environment = env
    try swapProc.run()
    swapProc.waitUntilExit()
    dummyApp.waitUntilExit()

    expectEqual(swapProc.terminationStatus, 0, "Swap script exits 0")
    let swappedVersion = try String(contentsOf: currentApp.appendingPathComponent("Contents/version.txt"), encoding: .utf8)
    expectEqual(swappedVersion, "0.9.0", "Current app replaced with staged version")
    expect(!fm.fileExists(atPath: stagingRoot.path), "Staging root removed after swap")
    expect(!fm.fileExists(atPath: backupApp.path), "Backup removed after swap")

    // 8b. Rollback when stagedApp move fails (missing stagedApp)
    let rollbackStaging = appsDir.appendingPathComponent(".OpenSCRL-update-rollback", isDirectory: true)
    let missingStaged = rollbackStaging.appendingPathComponent("DoesNotExist.app", isDirectory: true)
    let rollbackBackup = rollbackStaging.appendingPathComponent("Backup-Open-SCRL.app", isDirectory: true)
    try fm.createDirectory(at: rollbackStaging, withIntermediateDirectories: true)

    let rollbackProc = Process()
    rollbackProc.executableURL = URL(fileURLWithPath: "/bin/sh")
    rollbackProc.arguments = [
        "-c",
        UpdateCore.replaceAndRelaunchShellScript(),
        "_",
        String(dummyPID), // already exited
        currentApp.path,
        missingStaged.path,
        rollbackStaging.path,
        rollbackBackup.path,
    ]
    rollbackProc.environment = env
    rollbackProc.standardError = FileHandle.nullDevice
    try rollbackProc.run()
    rollbackProc.waitUntilExit()

    expect(rollbackProc.terminationStatus != 0, "Rollback script exits non-zero when staged move fails")
    expect(fm.fileExists(atPath: currentApp.path), "Original app restored after failed move")
    let restoredVersion = try String(contentsOf: currentApp.appendingPathComponent("Contents/version.txt"), encoding: .utf8)
    expectEqual(restoredVersion, "0.9.0", "Restored app retains pre-swap contents")
    expect(!fm.fileExists(atPath: rollbackStaging.path), "Staging root cleaned up after rollback")

    // 8c. Double-move failure: both staged move AND backup restore fail -> backup preserved intact
    if geteuid() != 0 {
        let doubleFailDir = root.appendingPathComponent("DoubleFail", isDirectory: true)
        let doubleFailApp = doubleFailDir.appendingPathComponent("Open-SCRL.app", isDirectory: true)
        let doubleFailStaging = doubleFailDir.appendingPathComponent(".OpenSCRL-update-doublefail", isDirectory: true)
        let doubleFailBackupBox = doubleFailStaging.appendingPathComponent("BackupBox", isDirectory: true)
        let doubleFailMissingStaged = doubleFailStaging.appendingPathComponent("DoesNotExist.app", isDirectory: true)

        try fm.createDirectory(at: doubleFailApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try "0.9.0-preserved".write(
            to: doubleFailApp.appendingPathComponent("Contents/version.txt"),
            atomically: true,
            encoding: .utf8
        )
        try fm.createDirectory(at: doubleFailBackupBox, withIntermediateDirectories: true)

        // Lock stagingRoot (0555) while keeping BackupBox writable (0755):
        // - `rm -rf BackupBox` fails to unlink BackupBox from stagingRoot
        // - `mv currentApp BackupBox` succeeds (moves Open-SCRL.app into BackupBox)
        // - `mv missingStaged currentApp` fails
        // - `mv BackupBox currentApp` fails (cannot unlink BackupBox from 0555 stagingRoot)
        // - stagingRoot must NOT be rm -rf'd, otherwise writable BackupBox/Open-SCRL.app would be wiped!
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: doubleFailStaging.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: doubleFailStaging.path) }

        let doubleFailProc = Process()
        doubleFailProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        doubleFailProc.arguments = [
            "-c",
            UpdateCore.replaceAndRelaunchShellScript(),
            "_",
            String(dummyPID),
            doubleFailApp.path,
            doubleFailMissingStaged.path,
            doubleFailStaging.path,
            doubleFailBackupBox.path,
        ]
        doubleFailProc.environment = env
        doubleFailProc.standardError = FileHandle.nullDevice
        try doubleFailProc.run()
        doubleFailProc.waitUntilExit()

        expect(doubleFailProc.terminationStatus != 0, "Double-fail script exits non-zero")
        expect(fm.fileExists(atPath: doubleFailStaging.path), "Staging root preserved when restore fails")
        let preservedBackupVersion = doubleFailBackupBox.appendingPathComponent("Open-SCRL.app/Contents/version.txt")
        expect(fm.fileExists(atPath: preservedBackupVersion.path), "Backup app contents preserved intact when restore fails")
        let preservedText = try String(contentsOf: preservedBackupVersion, encoding: .utf8)
        expectEqual(preservedText, "0.9.0-preserved", "Preserved backup matches original app")
    }
}

// MARK: - Main

@main
struct UpdaterCoreTests {
    static func main() {
        do {
            testAppVersion()
            try testSelectLatestMacRelease()
            testExtractWhatsNew()
            try testSHA256()
            testMinimumSystemVersion()
            try testInstallEligibility()
            testShouldRunAutomaticCheck()
            try testReplaceAndRelaunchScript()
        } catch {
            failed += 1
            fputs("UNCAUGHT ERROR: \(error)\n", stderr)
        }

        print("UpdaterCore tests: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
