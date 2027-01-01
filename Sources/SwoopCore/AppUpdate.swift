// SPDX-License-Identifier: MIT
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Swoop's own updater: the pure, testable parts (version maths, which release and which
/// file to take, whether to install by itself or just tell the user). The app does the
/// network, disk-image and signature work in Sources/Swoop/App/Updater.swift.
///
/// What goes over the network: once a day (while "Check for updates automatically" is on,
/// or when you choose Check for Updates…) Swoop makes one anonymous HTTPS GET for
///
///     https://api.github.com/repos/rubendenoronha/swoop/releases/latest
///
/// with no identifier, cookie, query string or body (User-Agent "Swoop"). GitHub answers
/// with the public description of the newest release. Only when that release is newer does
/// Swoop download its Swoop DMG from GitHub.
public enum AppUpdate {
    public static let owner = "rubendenoronha"
    public static let repo = "swoop"
    /// `releases/latest` never returns drafts or prereleases (so never the heartbeat prerelease).
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/rubendenoronha/swoop/releases/latest")!
    /// Always serves the newest DMG: the fallback that works whatever else fails.
    public static let downloadURL = URL(string: "https://github.com/rubendenoronha/swoop/releases/latest/download/Swoop.dmg")!
    public static let releasesPageURL = URL(string: "https://github.com/rubendenoronha/swoop/releases/latest")!
    public static let userAgent = "Swoop"
    /// Assets must come from this repo's release downloads.
    public static let assetURLPrefix = "https://github.com/rubendenoronha/swoop/releases/download/"
    /// A Swoop DMG is ~10 MB; anything far bigger is not ours.
    public static let maxAssetBytes: Int64 = 300_000_000
    public static let checkInterval: TimeInterval = 24 * 3600

    /// UserDefaults keys.
    public static let autoCheckKey = "updateAutoCheck"
    public static let autoInstallKey = "updateAutoInstall"
    public static let lastCheckKey = "updateLastCheck"
    public static let notifiedVersionKey = "updateNotifiedVersion"
    public static let pendingInstallKey = "updatePendingInstall"
    public static let autoCheckByDefault = true
    public static let autoInstallByDefault = true

    /// The exact request: a bare GET with no cookies.
    public static func makeCheckRequest() -> URLRequest {
        var r = URLRequest(url: latestReleaseAPI, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        r.httpMethod = "GET"
        r.httpShouldHandleCookies = false
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return r
    }
}

// MARK: - Versions

/// "0.2.7", "v0.2.7", "1.0.0-beta.2". Missing parts count as 0 ("0.3" == "0.3.0").
public struct SemVer: Comparable, CustomStringConvertible, Hashable {
    public let numbers: [Int]
    public let prerelease: [String]

    public init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }       // build metadata is ignored
        var pre: [String] = []
        if let dash = s.firstIndex(of: "-") {
            pre = s[s.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if pre.isEmpty || pre.contains(where: { $0.isEmpty }) { return nil }
            s = String(s[..<dash])
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        while nums.count < 3 { nums.append(0) }
        numbers = nums
        prerelease = pre
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }
    public var description: String {
        var trimmed = numbers
        while trimmed.count > 3 && trimmed.last == 0 { trimmed.removeLast() }
        return trimmed.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func == (a: SemVer, b: SemVer) -> Bool { !(a < b) && !(b < a) }
    public func hash(into h: inout Hasher) { h.combine(description) }

    public static func < (a: SemVer, b: SemVer) -> Bool {
        let n = max(a.numbers.count, b.numbers.count)
        for i in 0..<n {
            let x = i < a.numbers.count ? a.numbers[i] : 0, y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // A release is newer than any of its prereleases.
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true): return false
        case (true, false): return false
        case (false, true): return true
        default: break
        }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

// MARK: - GitHub release

public struct ReleaseAsset: Codable, Equatable {
    public let name: String
    public let browserDownloadURL: String
    public let size: Int64
    public init(name: String, browserDownloadURL: String, size: Int64) {
        self.name = name; self.browserDownloadURL = browserDownloadURL; self.size = size
    }
    enum CodingKeys: String, CodingKey { case name, size; case browserDownloadURL = "browser_download_url" }
}

public struct GitHubRelease: Codable, Equatable {
    public let tagName: String
    public let name: String?
    public let htmlURL: String?
    public let draft: Bool
    public let prerelease: Bool
    public let body: String?
    public let assets: [ReleaseAsset]

    public init(tagName: String, name: String? = nil, htmlURL: String? = nil, draft: Bool = false, prerelease: Bool = false,
                body: String? = nil, assets: [ReleaseAsset]) {
        self.tagName = tagName; self.name = name; self.htmlURL = htmlURL; self.draft = draft
        self.prerelease = prerelease; self.body = body; self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case name, draft, prerelease, body, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tagName = try c.decode(String.self, forKey: .tagName)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        htmlURL = try c.decodeIfPresent(String.self, forKey: .htmlURL)
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        body = try c.decodeIfPresent(String.self, forKey: .body)
        assets = try c.decodeIfPresent([ReleaseAsset].self, forKey: .assets) ?? []
    }

    public static func decode(_ data: Data) -> GitHubRelease? { try? JSONDecoder().decode(GitHubRelease.self, from: data) }

    /// The version this release ships, or nil when it isn't a normal Swoop release
    /// (draft, prerelease, the heartbeat release, a tag that isn't vX.Y.Z).
    public var version: SemVer? {
        guard !draft, !prerelease, tagName.lowercased().hasPrefix("v"), let v = SemVer(tagName), !v.isPrerelease else { return nil }
        return v
    }

    /// The release page, only if it's on this repo.
    public var safePageURL: URL {
        if let s = htmlURL, s.hasPrefix("https://github.com/\(AppUpdate.owner)/\(AppUpdate.repo)/releases/"), let u = URL(string: s) { return u }
        return AppUpdate.releasesPageURL
    }
}

public enum UpdateAssetSelector {
    /// The DMG to install: "Swoop-<version>.dmg" (immutable, matches the tag) or else
    /// "Swoop.dmg", and only from this repo's downloads for this tag, with a sane size.
    public static func select(from release: GitHubRelease) -> ReleaseAsset? {
        guard let v = release.version else { return nil }
        let wanted = ["Swoop-\(v).dmg", "Swoop-\(release.tagName.dropFirst()).dmg", "Swoop.dmg"]
        for name in wanted {
            if let a = release.assets.first(where: { $0.name == name }), isTrusted(a, tag: release.tagName) { return a }
        }
        return nil
    }

    public static func isTrusted(_ a: ReleaseAsset, tag: String) -> Bool {
        guard a.name.hasSuffix(".dmg"), !a.name.contains("/"), a.size > 0, a.size <= AppUpdate.maxAssetBytes else { return false }
        return a.browserDownloadURL == AppUpdate.assetURLPrefix + tag + "/" + a.name
    }
}

// MARK: - Where the running copy lives

public enum InstallLocation: Equatable {
    /// The app and its folder are writable: swap in place, no password.
    case writable
    /// e.g. /Applications for a standard user: needs an administrator's password.
    case needsAdmin
    /// Can't replace this copy (running from the DMG, App Translocation, a dev build…).
    case unsupported(String)

    public static func assess(bundlePath: String, parentWritable: Bool, bundleWritable: Bool, onReadOnlyVolume: Bool,
                              signedByTeam: Bool) -> InstallLocation {
        if bundlePath.contains("/AppTranslocation/") {
            return .unsupported("macOS is running Swoop from a temporary copy. Move Swoop to your Applications folder and open it from there.")
        }
        if onReadOnlyVolume || bundlePath.hasPrefix("/Volumes/Swoop") {
            return .unsupported("Swoop is running from the disk image. Drag it to Applications first.")
        }
        guard bundlePath.hasSuffix(".app") else { return .unsupported("This is a development build.") }
        guard signedByTeam else { return .unsupported("This copy of Swoop isn't signed with a Developer ID, so it can't verify updates.") }
        return parentWritable && bundleWritable ? .writable : .needsAdmin
    }
}

// MARK: - What to do

public enum UpdateDecision: Equatable {
    public enum Reason: String, Equatable {
        /// The user asked (Check for Updates…): always show the choice.
        case userAsked
        /// "Install updates automatically" is off.
        case autoInstallOff
        /// Would need an administrator's password: never prompt out of the blue.
        case needsAdmin
        /// This copy can't be replaced in place.
        case cannotInstallHere
        /// The release has no usable DMG.
        case noAsset
        /// Installing was tried and failed.
        case installFailed
    }

    case upToDate
    /// Install silently now (the app still waits until Swoop is idle).
    case install(version: SemVer, asset: ReleaseAsset)
    /// Tell the user: "Swoop X is available" with Download (and Install when `canInstall`).
    case offer(version: SemVer, asset: ReleaseAsset?, canInstall: Bool, reason: Reason)

    public var newVersion: SemVer? {
        switch self {
        case .upToDate: return nil
        case .install(let v, _), .offer(let v, _, _, _): return v
        }
    }
}

public enum UpdatePolicy {
    public static func decide(currentVersion: String, release: GitHubRelease, autoInstall: Bool, userInitiated: Bool,
                              location: InstallLocation) -> UpdateDecision {
        guard let latest = release.version, let current = SemVer(currentVersion), current < latest else { return .upToDate }
        guard let asset = UpdateAssetSelector.select(from: release) else {
            return .offer(version: latest, asset: nil, canInstall: false, reason: .noAsset)
        }
        if case .unsupported = location {
            return .offer(version: latest, asset: asset, canInstall: false, reason: .cannotInstallHere)
        }
        if userInitiated { return .offer(version: latest, asset: asset, canInstall: true, reason: .userAsked) }
        if !autoInstall { return .offer(version: latest, asset: asset, canInstall: true, reason: .autoInstallOff) }
        if location == .needsAdmin { return .offer(version: latest, asset: asset, canInstall: true, reason: .needsAdmin) }
        return .install(version: latest, asset: asset)
    }

    /// An automatic check tells the user about a given version at most once; a manual
    /// check always answers.
    public static func shouldNotify(_ d: UpdateDecision, userInitiated: Bool, alreadyNotified: String?) -> Bool {
        guard case .offer(let v, _, _, _) = d else { return false }
        return userInitiated || alreadyNotified != v.description
    }

    /// The downloaded app is only installed when every check passes.
    public static func verify(expectedVersion: SemVer, bundleVersion: String?, expectedBundleID: String, bundleID: String?,
                              runningTeamID: String?, candidateTeamID: String?, codesignOK: Bool, gatekeeperOK: Bool) -> String? {
        guard bundleID == expectedBundleID else { return "The update isn't Swoop (bundle ID \(bundleID ?? "missing"))." }
        guard let bv = bundleVersion.flatMap(SemVer.init), bv == expectedVersion else {
            return "The update's version (\(bundleVersion ?? "missing")) doesn't match \(expectedVersion)."
        }
        guard let team = runningTeamID, !team.isEmpty else { return "This copy of Swoop has no Developer ID team." }
        guard candidateTeamID == team else { return "The update is signed by a different developer." }
        guard codesignOK else { return "The update's code signature is not valid." }
        guard gatekeeperOK else { return "macOS Gatekeeper rejected the update (not notarised)." }
        return nil
    }
}

public enum UpdateSchedule {
    /// Automatic checks: on, and a day since the last successful one (or never checked, or
    /// the clock went backwards).
    public static func isDue(autoCheck: Bool, lastCheck: Date?, now: Date, interval: TimeInterval = AppUpdate.checkInterval) -> Bool {
        guard autoCheck else { return false }
        guard let last = lastCheck else { return true }
        let age = now.timeIntervalSince(last)
        return age < 0 || age >= interval
    }

    /// A silent install waits until Swoop isn't in use.
    public static func canInstallNow(windowsVisible: Bool, busy: Bool) -> Bool { !windowsVisible && !busy }
}
