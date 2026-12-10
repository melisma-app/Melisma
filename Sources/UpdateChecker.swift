import AppKit
import CryptoKit
import Foundation

struct UpdateRelease: Equatable, Sendable {
    let version: String
    let tagName: String
    let releasePageURL: URL
    let dmgURL: URL?
    let sha256URL: URL?
    let dmgSize: Int64?
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(UpdateRelease)
    case downloading(Double)
    case verifying
    case installing
    case manualInstallRequired
    case failed(String)
}

enum UpdateError: LocalizedError {
    case disallowedURL
    case httpStatus(Int)
    case missingReleaseAssets
    case invalidChecksumFile
    case checksumMismatch
    case mountFailed
    case invalidBundle(String)
    case codeSignatureInvalid
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .disallowedURL:
            return "Blocked disallowed update URL"
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .missingReleaseAssets:
            return "Missing DMG or SHA-256 asset"
        case .invalidChecksumFile:
            return "Invalid SHA-256 checksum file"
        case .checksumMismatch:
            return "SHA-256 verification failed"
        case .mountFailed:
            return "Failed to mount update image"
        case .invalidBundle(let detail):
            return "Invalid app bundle (\(detail))"
        case .codeSignatureInvalid:
            return "Code signature verification failed"
        case .installFailed(let detail):
            return detail
        }
    }
}

private final class AllowlistRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdateChecker.isAllowedUpdateURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: Int64?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let htmlURL: String
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft
        case prerelease
        case htmlURL = "html_url"
        case assets
    }
}

final class UpdateChecker: Sendable {
    static let expectedBundleID = "app.melisma.Melisma"
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/melisma-app/Melisma/releases/latest")!
    static let latestReleaseWebURL = URL(string: "https://github.com/melisma-app/Melisma/releases/latest")!
    static let fallbackReleasesPageURL = URL(string: "https://github.com/melisma-app/Melisma/releases")!

    static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]

    private let redirectDelegate = AllowlistRedirectDelegate()

    // MARK: - Pure Validation Helpers (internal for direct E2E verification)

    static func normalizedVersionString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        guard let cand = parseSemVer(candidate), let curr = parseSemVer(current) else {
            return false
        }

        let count = max(cand.core.count, curr.core.count)
        for idx in 0..<count {
            let a = idx < cand.core.count ? cand.core[idx] : 0
            let b = idx < curr.core.count ? curr.core[idx] : 0
            if a != b {
                return a > b
            }
        }

        switch (cand.prerelease, curr.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            // Stable release is newer than prerelease of the same core version.
            return true
        case (.some, nil):
            // Prerelease is older than stable release of the same core version.
            return false
        case (.some(let a), .some(let b)):
            return a.compare(b, options: .numeric) == .orderedDescending
        }
    }

    private static func isValidSemVerIdentifier(_ str: Substring) -> Bool {
        guard !str.isEmpty, !str.contains("..") else { return false }
        for scalar in str.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 48 && v <= 57) // 0-9
                || (v >= 65 && v <= 90)   // A-Z
                || (v >= 97 && v <= 122)  // a-z
                || v == 45 || v == 46     // - or .
            if !ok { return false }
        }
        return true
    }

    private static func parseSemVer(_ raw: String) -> (core: [Int], prerelease: String?)? {
        let cleaned = normalizedVersionString(raw)
        guard !cleaned.isEmpty, !cleaned.contains("/"), !cleaned.contains("..") else {
            return nil
        }

        let buildParts = cleaned.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        if buildParts.count == 2 && !isValidSemVerIdentifier(buildParts[1]) {
            return nil
        }

        let parts = buildParts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        var prerelease: String? = nil
        if parts.count == 2 {
            guard isValidSemVerIdentifier(parts[1]) else { return nil }
            prerelease = String(parts[1])
        }

        let coreSegments = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard !coreSegments.isEmpty else { return nil }
        var core: [Int] = []
        core.reserveCapacity(coreSegments.count)
        for seg in coreSegments {
            guard !seg.isEmpty,
                  seg.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let val = Int(seg)
            else {
                return nil
            }
            core.append(val)
        }
        return (core: core, prerelease: prerelease)
    }

    static func isAllowedUpdateURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return false
        }
        guard url.user == nil, url.password == nil else {
            return false
        }
        guard let host = url.host?.lowercased(), allowedHosts.contains(host) else {
            return false
        }
        return true
    }

    static func parseSHA256(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstToken = trimmed.split(whereSeparator: { $0.isWhitespace }).first else {
            return nil
        }
        let hex = String(firstToken).lowercased()
        guard hex.count == 64 else { return nil }
        for scalar in hex.unicodeScalars {
            let isDigit = (scalar.value >= 48 && scalar.value <= 57)
            let isLowerHex = (scalar.value >= 97 && scalar.value <= 102)
            if !isDigit && !isLowerHex {
                return nil
            }
        }
        return hex
    }

    static func verifySHA256(fileURL: URL, expectedHex: String) throws -> Bool {
        guard let normalizedExpected = parseSHA256(expectedHex) else {
            return false
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        let actualHex = digest.map { String(format: "%02x", $0) }.joined()
        return actualHex == normalizedExpected
    }

    static func verifyAndInspectMountedApp(at mountPoint: URL, expectedVersion: String) throws -> URL {
        let appURL = mountPoint.appendingPathComponent("Melisma.app", isDirectory: true)
        guard let values = try? appURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              values.isSymbolicLink != true,
              values.isDirectory == true
        else {
            throw UpdateError.invalidBundle("Melisma.app missing or symlink")
        }

        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw UpdateError.invalidBundle("unreadable Info.plist")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String ?? ""
        guard bundleID == expectedBundleID else {
            throw UpdateError.invalidBundle("unexpected bundle ID \(bundleID)")
        }

        let shortVersion = plist["CFBundleShortVersionString"] as? String ?? ""
        guard normalizedVersionString(shortVersion) == normalizedVersionString(expectedVersion) else {
            throw UpdateError.invalidBundle("version mismatch \(shortVersion) != \(expectedVersion)")
        }

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        guard verifyResult.status == 0 else {
            throw UpdateError.codeSignatureInvalid
        }

        return appURL
    }

    static func isWritableInstallTarget(_ appURL: URL) -> Bool {
        let standardized = appURL.standardizedFileURL
        guard standardized.pathExtension == "app" else { return false }
        guard !standardized.path.contains("/AppTranslocation/") else { return false }
        let parentPath = standardized.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parentPath)
            && FileManager.default.isWritableFile(atPath: standardized.path)
    }

    static func mountDMG(at dmgURL: URL) throws -> URL {
        let result = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-plist"]
        )
        guard result.status == 0 else {
            throw UpdateError.mountFailed
        }
        guard let plist = try PropertyListSerialization.propertyList(from: result.stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]]
        else {
            throw UpdateError.mountFailed
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                return URL(fileURLWithPath: mountPoint, isDirectory: true)
            }
        }
        throw UpdateError.mountFailed
    }

    static func detachDMG(at mountPoint: URL) {
        _ = try? runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["detach", mountPoint.path, "-force"]
        )
    }

    static func installAppBundle(from mountedAppURL: URL, replacing currentAppURL: URL) throws {
        let parentDir = currentAppURL.deletingLastPathComponent()
        let stagedURL = parentDir.appendingPathComponent(".Melisma-update-\(UUID().uuidString).app", isDirectory: true)
        var stagedExists = false
        defer {
            if stagedExists {
                try? FileManager.default.removeItem(at: stagedURL)
            }
        }

        let dittoResult = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: [mountedAppURL.path, stagedURL.path]
        )
        guard dittoResult.status == 0 else {
            throw UpdateError.installFailed("Failed to copy update bundle")
        }
        stagedExists = true

        // Best-effort quarantine strip for freshly downloaded DMG payloads.
        _ = try? runProcess(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", stagedURL.path]
        )

        _ = try FileManager.default.replaceItemAt(
            currentAppURL,
            withItemAt: stagedURL,
            backupItemName: nil,
            options: .usingNewMetadataOnly
        )
        stagedExists = false
    }

    // MARK: - Network Check & Install Pipeline

    private func makeSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 120)
        return URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }

    static func decodeReleasePayload(_ data: Data, currentVersion: String) throws -> UpdateState {
        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        if payload.draft || payload.prerelease {
            return .upToDate
        }

        let candidateVersion = Self.normalizedVersionString(payload.tagName)
        guard Self.isVersion(candidateVersion, newerThan: currentVersion) else {
            return .upToDate
        }

        let releasePageURL: URL
        if let parsedPage = URL(string: payload.htmlURL), Self.isAllowedUpdateURL(parsedPage) {
            releasePageURL = parsedPage
        } else {
            releasePageURL = Self.fallbackReleasesPageURL
        }

        let dmgAsset = payload.assets.first { $0.name.lowercased().hasSuffix("arm64.dmg") }
        let shaAsset: GitHubReleasePayload.Asset?
        if let dmgAsset {
            shaAsset = payload.assets.first(where: { $0.name.lowercased() == "\(dmgAsset.name.lowercased()).sha256" })
                ?? payload.assets.first(where: { $0.name.lowercased().hasSuffix("arm64.dmg.sha256") })
                ?? payload.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg.sha256") })
        } else {
            shaAsset = nil
        }

        let dmgURL: URL? = dmgAsset.flatMap { URL(string: $0.browserDownloadURL) }.flatMap { Self.isAllowedUpdateURL($0) ? $0 : nil }
        let sha256URL: URL? = shaAsset.flatMap { URL(string: $0.browserDownloadURL) }.flatMap { Self.isAllowedUpdateURL($0) ? $0 : nil }

        let release = UpdateRelease(
            version: candidateVersion,
            tagName: payload.tagName,
            releasePageURL: releasePageURL,
            dmgURL: dmgURL,
            sha256URL: sha256URL,
            dmgSize: dmgAsset?.size
        )
        return .available(release)
    }

    func checkForUpdates(currentVersion: String) async throws -> UpdateState {
        let apiURL = Self.latestReleaseAPIURL
        guard Self.isAllowedUpdateURL(apiURL) else {
            throw UpdateError.disallowedURL
        }

        let session = makeSession(timeout: 15)
        defer { session.finishTasksAndInvalidate() }

        let userAgent = "Melisma/\(Self.normalizedVersionString(currentVersion))"
        var request = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpStatus(0)
        }
        guard let finalURL = http.url, Self.isAllowedUpdateURL(finalURL) else {
            throw UpdateError.disallowedURL
        }

        if http.statusCode == 200 {
            return try Self.decodeReleasePayload(data, currentVersion: currentVersion)
        }

        if http.statusCode == 403 || http.statusCode == 429 {
            return try await checkForUpdatesViaWebRedirect(
                currentVersion: currentVersion,
                session: session,
                userAgent: userAgent
            )
        }

        throw UpdateError.httpStatus(http.statusCode)
    }

    private func checkForUpdatesViaWebRedirect(
        currentVersion: String,
        session: URLSession,
        userAgent: String
    ) async throws -> UpdateState {
        let webURL = Self.latestReleaseWebURL
        guard Self.isAllowedUpdateURL(webURL) else {
            throw UpdateError.disallowedURL
        }

        var headReq = URLRequest(url: webURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        headReq.httpMethod = "HEAD"
        headReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (_, response) = try await session.data(for: headReq)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpStatus(0)
        }
        guard let finalURL = http.url, Self.isAllowedUpdateURL(finalURL) else {
            throw UpdateError.disallowedURL
        }
        guard http.statusCode == 200 else {
            throw UpdateError.httpStatus(http.statusCode)
        }

        let marker = "/releases/tag/"
        guard let range = finalURL.path.range(of: marker) else {
            return .upToDate
        }
        let rawTag = String(finalURL.path[range.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rawTag.isEmpty, !rawTag.contains("/") else {
            return .upToDate
        }

        let candidateVersion = Self.normalizedVersionString(rawTag)
        guard Self.parseSemVer(candidateVersion) != nil else {
            return .upToDate
        }
        guard Self.isVersion(candidateVersion, newerThan: currentVersion) else {
            return .upToDate
        }

        let dmgURLString = "https://github.com/melisma-app/Melisma/releases/download/\(rawTag)/Melisma-\(candidateVersion)-arm64.dmg"
        let shaURLString = "\(dmgURLString).sha256"

        var verifiedDMGURL: URL? = nil
        var dmgSize: Int64? = nil
        if let candidateDMG = URL(string: dmgURLString), Self.isAllowedUpdateURL(candidateDMG) {
            let headInfo = await verifyAssetHead(url: candidateDMG, session: session, userAgent: userAgent)
            if headInfo.ok {
                verifiedDMGURL = candidateDMG
                dmgSize = headInfo.contentLength
            }
        }

        var verifiedSHAURL: URL? = nil
        if let candidateSHA = URL(string: shaURLString), Self.isAllowedUpdateURL(candidateSHA) {
            if await verifyAssetHead(url: candidateSHA, session: session, userAgent: userAgent).ok {
                verifiedSHAURL = candidateSHA
            }
        }

        let release = UpdateRelease(
            version: candidateVersion,
            tagName: rawTag,
            releasePageURL: finalURL,
            dmgURL: verifiedDMGURL,
            sha256URL: verifiedSHAURL,
            dmgSize: dmgSize
        )
        return .available(release)
    }

    private func verifyAssetHead(
        url: URL,
        session: URLSession,
        userAgent: String
    ) async -> (ok: Bool, contentLength: Int64?) {
        guard Self.isAllowedUpdateURL(url) else { return (false, nil) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "HEAD"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let finalURL = http.url,
              Self.isAllowedUpdateURL(finalURL)
        else {
            return (false, nil)
        }
        let length: Int64? = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        return (true, length)
    }

    func downloadAndInstall(
        _ release: UpdateRelease,
        currentVersion: String,
        onState: @escaping @MainActor @Sendable (UpdateState) -> Void
    ) async {
        guard let dmgURL = release.dmgURL,
              let sha256URL = release.sha256URL,
              Self.isAllowedUpdateURL(dmgURL),
              Self.isAllowedUpdateURL(sha256URL)
        else {
            await onState(.failed(UpdateError.missingReleaseAssets.localizedDescription))
            return
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("melisma-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            await onState(.failed(error.localizedDescription))
            return
        }
        defer {
            try? FileManager.default.removeItem(at: workDir)
        }

        let session = makeSession(timeout: 30)
        defer { session.finishTasksAndInvalidate() }

        let userAgent = "Melisma/\(Self.normalizedVersionString(currentVersion))"

        do {
            await onState(.downloading(0))

            // 1. Download & parse .sha256
            var shaReq = URLRequest(url: sha256URL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            shaReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (shaData, shaResponse) = try await session.data(for: shaReq)
            guard let shaHTTP = shaResponse as? HTTPURLResponse else {
                throw UpdateError.httpStatus(0)
            }
            guard let finalSHAURL = shaHTTP.url, Self.isAllowedUpdateURL(finalSHAURL) else {
                throw UpdateError.disallowedURL
            }
            guard shaHTTP.statusCode == 200 else {
                throw UpdateError.httpStatus(shaHTTP.statusCode)
            }
            guard let shaText = String(data: shaData, encoding: .utf8),
                  let expectedHex = Self.parseSHA256(shaText)
            else {
                throw UpdateError.invalidChecksumFile
            }

            // 2. Stream-download .dmg with live progress
            var dmgReq = URLRequest(url: dmgURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            dmgReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (bytes, dmgResponse) = try await session.bytes(for: dmgReq)
            guard let dmgHTTP = dmgResponse as? HTTPURLResponse else {
                throw UpdateError.httpStatus(0)
            }
            guard let finalDMGURL = dmgHTTP.url, Self.isAllowedUpdateURL(finalDMGURL) else {
                throw UpdateError.disallowedURL
            }
            guard dmgHTTP.statusCode == 200 else {
                throw UpdateError.httpStatus(dmgHTTP.statusCode)
            }

            guard Self.parseSemVer(release.version) != nil else {
                throw UpdateError.invalidBundle("malformed version \(release.version)")
            }
            let dmgFilename = "Melisma-\(Self.normalizedVersionString(release.version))-arm64.dmg"
            let dmgFileURL = workDir.appendingPathComponent(dmgFilename)
            guard dmgFileURL.standardizedFileURL.deletingLastPathComponent() == workDir.standardizedFileURL else {
                throw UpdateError.installFailed("Invalid download destination")
            }
            FileManager.default.createFile(atPath: dmgFileURL.path, contents: nil)
            let fileHandle = try FileHandle(forWritingTo: dmgFileURL)

            let expectedLength: Int64 = dmgHTTP.expectedContentLength > 0
                ? dmgHTTP.expectedContentLength
                : (release.dmgSize ?? 0)

            var downloaded: Int64 = 0
            var buffer = Data()
            buffer.reserveCapacity(65_536)
            var lastReportedProgress: Double = 0
            var lastProgressTime = ProcessInfo.processInfo.systemUptime

            do {
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count >= 65_536 {
                        try fileHandle.write(contentsOf: buffer)
                        downloaded += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)

                        if expectedLength > 0 {
                            let fraction = min(1.0, max(0.0, Double(downloaded) / Double(expectedLength)))
                            let now = ProcessInfo.processInfo.systemUptime
                            if fraction - lastReportedProgress >= 0.02 || now - lastProgressTime >= 0.08 {
                                lastReportedProgress = fraction
                                lastProgressTime = now
                                await onState(.downloading(fraction))
                            }
                        }
                    }
                }
                if !buffer.isEmpty {
                    try fileHandle.write(contentsOf: buffer)
                    downloaded += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: false)
                }
                try fileHandle.close()
            } catch {
                try? fileHandle.close()
                try? FileManager.default.removeItem(at: dmgFileURL)
                throw error
            }

            await onState(.downloading(1.0))

            // 3. Verify SHA-256 checksum
            await onState(.verifying)
            let verified = try Self.verifySHA256(fileURL: dmgFileURL, expectedHex: expectedHex)
            guard verified else {
                try? FileManager.default.removeItem(at: dmgFileURL)
                throw UpdateError.checksumMismatch
            }

            // 4. Mount silently, verify bundle ID + version + codesign
            await onState(.installing)
            let mountPoint = try Self.mountDMG(at: dmgFileURL)
            var isMounted = true
            defer {
                if isMounted {
                    Self.detachDMG(at: mountPoint)
                }
            }

            let mountedAppURL = try Self.verifyAndInspectMountedApp(
                at: mountPoint,
                expectedVersion: release.version
            )

            // 5. Writable in-place swap vs read-only / App Translocation fallback
            let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
            if Self.isWritableInstallTarget(currentAppURL) {
                try Self.installAppBundle(from: mountedAppURL, replacing: currentAppURL)
                Self.detachDMG(at: mountPoint)
                isMounted = false

                try Self.launchRelaunchHelper(
                    parentPID: ProcessInfo.processInfo.processIdentifier,
                    appPath: currentAppURL.path
                )
                await MainActor.run {
                    NSApp.terminate(nil)
                }
            } else {
                Self.detachDMG(at: mountPoint)
                isMounted = false

                let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
                let destURL = downloadsDir.appendingPathComponent(dmgFilename)
                guard destURL.standardizedFileURL.deletingLastPathComponent() == downloadsDir.standardizedFileURL else {
                    throw UpdateError.installFailed("Invalid Downloads destination")
                }
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try? FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: dmgFileURL, to: destURL)
                await MainActor.run {
                    _ = NSWorkspace.shared.open(destURL)
                }
                await onState(.manualInstallRequired)
            }
        } catch {
            await onState(.failed(error.localizedDescription))
        }
    }

    static func launchRelaunchHelper(parentPID: pid_t, appPath: String) throws {
        // Strictly positional args ($1, $2) — zero string interpolation into shell code.
        let script = """
        pid="$1"
        app="$2"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        open -g "$app"
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "melisma-relaunch", "\(parentPID)", appPath]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private static func runProcess(executable: String, arguments: [String]) throws -> (status: Int32, stdout: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, outData)
    }
}
