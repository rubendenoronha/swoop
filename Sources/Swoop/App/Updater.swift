// SPDX-License-Identifier: MIT
import AppKit
import Security
import SwoopCore

/// Swoop's built-in updater.
///
/// Checks GitHub's `releases/latest` about a minute after launch and then once a day (see
/// SwoopCore/AppUpdate.swift for exactly what is sent), or when the user chooses
/// Check for Updates…. A newer release is downloaded, its disk image mounted read-only, and
/// the new Swoop.app only installed if its code signature is valid, it is signed by the same
/// Developer ID team as the running copy, Gatekeeper accepts it (notarised) and its version
/// matches the release. The running copy is swapped atomically and kept until the new one
/// has launched; if the new one doesn't start, the relaunch helper puts the old one back.
/// Anything that can't be done safely falls back to "Swoop X is available" with a Download
/// button for releases/latest/download/Swoop.dmg.
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    enum Status: Equatable {
        case idle, checking, upToDate
        case available(String)
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastCheck: Date?
    /// The newer release last found, for the Settings row.
    @Published private(set) var availableVersion: String?
    @Published private(set) var availableCanInstall = false

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var idleTimer: Timer?
    private var busy = false
    private var lastRelease: GitHubRelease?
    private var lastAsset: ReleaseAsset?
    private var waitingSilentInstall: (SemVer, ReleaseAsset, GitHubRelease)?
    private var progressObservation: NSKeyValueObservation?
    private var isPreview = false

    static let failedVersionKey = "updateFailedVersion"

    var currentVersion: String { versionOverride ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    private var versionOverride: String?

    private init() {}

    // MARK: Start / schedule

    func start() {
        lastCheck = defaults.object(forKey: AppUpdate.lastCheckKey) as? Date
        finishPendingInstall()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.checkIfDue(force: true) }
        timer?.invalidate()
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue(force: false) }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// `force`: the launch check (still only when automatic checks are on).
    func checkIfDue(force: Bool) {
        let auto = Prefs.shared.autoCheckUpdates
        if force ? auto : UpdateSchedule.isDue(autoCheck: auto, lastCheck: lastCheck, now: Date()) {
            check(userInitiated: false)
        }
    }

    func settingsChanged() {
        if Prefs.shared.autoCheckUpdates { checkIfDue(force: false) }
    }

    // MARK: Check

    func check(userInitiated: Bool) {
        guard !isPreview else { return }
        if busy {
            if userInitiated { Notifier.show("Swoop is already checking for updates") }
            return
        }
        busy = true
        status = .checking
        if userInitiated { Notifier.show("Checking for updates…") }
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: AppUpdate.makeCheckRequest()) { [weak self] data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let release = (error == nil && code == 200) ? data.flatMap(GitHubRelease.decode) : nil
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = false
                if let r = release {
                    self.handle(r, userInitiated: userInitiated)
                } else {
                    let why = error?.localizedDescription ?? (code == 403 || code == 429 ? "GitHub is busy (rate limit)." : "GitHub answered \(code).")
                    self.status = .failed("Couldn't check: \(why)")
                    if userInitiated { self.presentCheckFailed(why) }
                }
            }
            session.finishTasksAndInvalidate()
        }.resume()
    }

    private func handle(_ release: GitHubRelease, userInitiated: Bool) {
        let now = Date()
        lastCheck = now
        defaults.set(now, forKey: AppUpdate.lastCheckKey)
        lastRelease = release
        var decision = UpdatePolicy.decide(currentVersion: currentVersion, release: release,
                                           autoInstall: Prefs.shared.autoInstallUpdates, userInitiated: userInitiated,
                                           location: UpdateInstaller.currentLocation())
        // A version that already failed to install here isn't retried silently.
        if case .install(let v, let a) = decision, defaults.string(forKey: Self.failedVersionKey) == v.description {
            decision = .offer(version: v, asset: a, canInstall: true, reason: .installFailed)
        }
        switch decision {
        case .upToDate:
            status = .upToDate
            availableVersion = nil
            if userInitiated { Actions.info("Swoop is up to date", "You have Swoop \(currentVersion), the newest version.") }
        case .install(let v, let asset):
            availableVersion = v.description
            availableCanInstall = true
            lastAsset = asset
            status = .available(v.description)
            waitingSilentInstall = (v, asset, release)
            installWhenIdle()
        case .offer(let v, let asset, let canInstall, let reason):
            availableVersion = v.description
            availableCanInstall = canInstall
            lastAsset = asset
            status = .available(v.description)
            if UpdatePolicy.shouldNotify(decision, userInitiated: userInitiated,
                                         alreadyNotified: defaults.string(forKey: AppUpdate.notifiedVersionKey)) {
                if !userInitiated { defaults.set(v.description, forKey: AppUpdate.notifiedVersionKey) }
                presentOffer(version: v, release: release, asset: asset, canInstall: canInstall, reason: reason)
            }
        }
    }

    // MARK: Install

    /// Settings' "Install and Relaunch" button.
    func installAvailable() {
        guard let r = lastRelease, let v = r.version, let a = lastAsset else { openDownload(); return }
        install(version: v, asset: a, release: r, interactive: true)
    }

    private func installWhenIdle() {
        idleTimer?.invalidate()
        let attempt: () -> Bool = { [weak self] in
            guard let self = self, let (v, a, r) = self.waitingSilentInstall else { return true }
            guard UpdateSchedule.canInstallNow(windowsVisible: Self.swoopWindowsVisible, busy: self.busy) else { return false }
            self.waitingSilentInstall = nil
            self.install(version: v, asset: a, release: r, interactive: false)
            return true
        }
        if attempt() { return }
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] timer in
            if attempt() { timer.invalidate(); self?.idleTimer = nil }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    /// Any Swoop window the user might be working in.
    static var swoopWindowsVisible: Bool {
        LauncherController.shared.isVisible || NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
    }

    private func install(version: SemVer, asset: ReleaseAsset, release: GitHubRelease, interactive: Bool) {
        guard !busy, let url = URL(string: asset.browserDownloadURL) else { return }
        busy = true
        status = .downloading(0)
        if interactive { Notifier.show("Downloading Swoop \(version)…") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("SwoopUpdate-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let session = URLSession(configuration: .ephemeral)
        let task = session.downloadTask(with: url) { [weak self] tmp, response, error in
            var dmg: URL?
            var problem: String?
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let tmp = tmp, error == nil, code == 200 {
                let dest = work.appendingPathComponent("Swoop.dmg")
                do {
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? -1
                    if size == asset.size { dmg = dest } else { problem = "The download was incomplete." }
                } catch { problem = "Couldn't save the download." }
            } else {
                problem = error?.localizedDescription ?? "The download failed (HTTP \(code))."
            }
            session.finishTasksAndInvalidate()
            guard let self = self else { return }
            guard let dmgURL = dmg else {
                DispatchQueue.main.async { self.installFailed(version: version, release: release, asset: asset, problem ?? "Download failed.", work: work) }
                return
            }
            DispatchQueue.main.async { self.status = .installing; self.progressObservation = nil }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = UpdateInstaller.installUpdate(dmg: dmgURL, expected: version, work: work, interactive: interactive)
                DispatchQueue.main.async {
                    switch result {
                    case .success(let relaunch):
                        self.defaults.removeObject(forKey: Self.failedVersionKey)
                        self.relaunch(with: relaunch)
                    case .failure(let e):
                        self.installFailed(version: version, release: release, asset: asset, e.message, work: work)
                    }
                }
            }
        }
        progressObservation = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let f = p.fractionCompleted
            DispatchQueue.main.async { if case .downloading = self?.status { self?.status = .downloading(f) } }
        }
        task.resume()
    }

    private func installFailed(version: SemVer, release: GitHubRelease, asset: ReleaseAsset, _ message: String, work: URL) {
        busy = false
        progressObservation = nil
        try? FileManager.default.removeItem(at: work)
        status = .failed(message)
        if message == UpdateInstaller.cancelledMessage {
            status = .available(version.description)
            return
        }
        NSLog("Swoop update to \(version) failed: \(message)")
        defaults.set(version.description, forKey: Self.failedVersionKey)
        defaults.set(version.description, forKey: AppUpdate.notifiedVersionKey)
        availableCanInstall = false
        presentOffer(version: version, release: release, asset: asset, canInstall: false, reason: .installFailed, detail: message)
    }

    private func relaunch(with r: UpdateInstaller.Relaunch) {
        // Written before quitting so the new copy can finish the job (and the check below).
        defaults.set(["version": r.version, "previous": r.previousCopy ?? "", "app": r.appPath], forKey: AppUpdate.pendingInstallKey)
        defaults.synchronize()
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [r.helperScript, String(ProcessInfo.processInfo.processIdentifier), r.appPath, r.previousCopy ?? ""]
        do {
            try helper.run()
        } catch {
            busy = false
            Actions.info("Swoop \(r.version) is installed", "Quit Swoop and open it again to start the new version.")
            return
        }
        NSApp.terminate(nil)
    }

    /// On the first launch after an update: remove the kept previous copy once this one is
    /// clearly running, and forget the pending record.
    private func finishPendingInstall() {
        guard let p = defaults.dictionary(forKey: AppUpdate.pendingInstallKey) as? [String: String] else { return }
        let expected = p["version"] ?? ""
        let previous = p["previous"] ?? ""
        if SemVer(currentVersion) == SemVer(expected) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                UpdateInstaller.removePreviousCopy(previous)
                self?.defaults.removeObject(forKey: AppUpdate.pendingInstallKey)
            }
        } else {
            // The new version didn't come up and the helper restored this one.
            defaults.set(expected, forKey: Self.failedVersionKey)
            defaults.removeObject(forKey: AppUpdate.pendingInstallKey)
        }
    }

    // MARK: Fallbacks

    func openDownload() { NSWorkspace.shared.open(AppUpdate.downloadURL) }
    func openReleaseNotes() { NSWorkspace.shared.open(lastRelease?.safePageURL ?? AppUpdate.releasesPageURL) }

    private func presentOffer(version: SemVer, release: GitHubRelease, asset: ReleaseAsset?, canInstall: Bool,
                              reason: UpdateDecision.Reason, detail: String? = nil) {
        var info = "You have Swoop \(currentVersion)."
        switch reason {
        case .needsAdmin: info += " Installing it needs an administrator's password."
        case .cannotInstallHere:
            if case .unsupported(let why) = UpdateInstaller.currentLocation() { info += " " + why }
            info += " Download the new version and drag it to Applications."
        case .noAsset: info += " Download it from GitHub and drag it to Applications."
        case .installFailed:
            info += " Swoop couldn't install it by itself" + (detail.map { ": \($0)" } ?? ".") + " Download it and drag it to Applications to replace this copy."
        case .userAsked, .autoInstallOff: break
        }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Swoop \(version) is available"
        a.informativeText = info
        a.icon = NSApp.applicationIconImage
        var buttons: [(String, () -> Void)] = []
        if canInstall, let asset = asset {
            buttons.append(("Install and Relaunch", { [weak self] in self?.install(version: version, asset: asset, release: release, interactive: true) }))
        }
        buttons.append(("Download", { [weak self] in self?.openDownload() }))
        buttons.append(("Release Notes", { [weak self] in self?.openReleaseNotes() }))
        buttons.append(("Later", {}))
        for b in buttons { a.addButton(withTitle: b.0) }
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if r >= 0 && r < buttons.count { buttons[r].1() }
    }

    private func presentCheckFailed(_ why: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Couldn't check for updates"
        a.informativeText = "\(why)\n\nYou can always get the newest Swoop from GitHub."
        a.addButton(withTitle: "Download Latest")
        a.addButton(withTitle: "OK")
        if a.runModal() == .alertFirstButtonReturn { openDownload() }
    }

    // MARK: Screenshots

    func preview(status: Status, lastCheck: Date?, available: String?, version: String) {
        isPreview = true
        versionOverride = version
        self.status = status
        self.lastCheck = lastCheck
        self.availableVersion = available
        self.availableCanInstall = available != nil
    }
}

// MARK: - Installer (runs off the main thread)

enum UpdateInstaller {
    struct Failure: Error { let message: String }
    struct Relaunch {
        let version: String
        let appPath: String
        let previousCopy: String?
        let helperScript: String
    }

    static let cancelledMessage = "Cancelled."
    private static let renameSwap: UInt32 = 0x0000_0002     // RENAME_SWAP (sys/stdio.h)

    // MARK: Where we are

    static func currentLocation() -> InstallLocation {
        let path = Bundle.main.bundlePath
        let parent = (path as NSString).deletingLastPathComponent
        let fm = FileManager.default
        let ro = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        return InstallLocation.assess(bundlePath: path, parentWritable: fm.isWritableFile(atPath: parent),
                                      bundleWritable: fm.isWritableFile(atPath: path), onReadOnlyVolume: ro,
                                      signedByTeam: runningTeamID() != nil)
    }

    // MARK: Signatures

    static func runningTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let c = code else { return nil }
        var s: SecStaticCode?
        guard SecCodeCopyStaticCode(c, SecCSFlags(), &s) == errSecSuccess, let st = s else { return nil }
        return teamID(of: st)
    }

    static func teamID(at url: URL) -> String? {
        var s: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &s) == errSecSuccess, let st = s else { return nil }
        return teamID(of: st)
    }

    private static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return nil }
        let t = d[kSecCodeInfoTeamIdentifier as String] as? String
        return (t?.isEmpty ?? true) ? nil : t
    }

    /// Security framework check: Apple-anchored, our bundle ID, our team, every nested item.
    static func satisfiesRequirement(_ app: URL, bundleID: String, team: String) -> Bool {
        var s: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &s) == errSecSuccess, let st = s else { return false }
        var req: SecRequirement?
        let text = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecRequirementCreateWithString(text as CFString, SecCSFlags(), &req) == errSecSuccess, let r = req else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckNestedCode))
        return SecStaticCodeCheckValidity(st, flags, r) == errSecSuccess
    }

    // MARK: Tools

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    static func attach(_ dmg: URL, under dir: URL) -> String? {
        let r = run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountrandom", dir.path, "-plist", dmg.path])
        guard r.status == 0, let start = r.output.range(of: "<?xml"),
              let plistData = String(r.output[start.lowerBound...]).data(using: .utf8) else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let ents = plist["system-entities"] as? [[String: Any]] else { return nil }
        return ents.compactMap { $0["mount-point"] as? String }.first
    }

    static func detach(_ mount: String) {
        if run("/usr/bin/hdiutil", ["detach", mount, "-quiet"]).status != 0 {
            run("/usr/bin/hdiutil", ["detach", mount, "-force", "-quiet"])
        }
    }

    // MARK: Install

    static func installUpdate(dmg: URL, expected: SemVer, work: URL, interactive: Bool) -> Result<Relaunch, Failure> {
        let fm = FileManager.default
        let dest = URL(fileURLWithPath: Bundle.main.bundlePath)
        let location = currentLocation()
        if case .unsupported(let why) = location { return .failure(Failure(message: why)) }
        // Never act on anything but this Swoop bundle (and never on Pax).
        guard dest.pathExtension == "app", !PaxProtection.isProtectedPath(dest.path),
              let bundleID = Bundle.main.bundleIdentifier, bundleID == "com.swoopkey.swoop" else {
            return .failure(Failure(message: "This copy of Swoop can't be replaced automatically."))
        }
        guard let team = runningTeamID() else { return .failure(Failure(message: "This copy of Swoop has no Developer ID team.")) }

        let mountDir = work.appendingPathComponent("mnt", isDirectory: true)
        try? fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
        guard let mount = attach(dmg, under: mountDir) else { return .failure(Failure(message: "Couldn't open the disk image.")) }
        defer { detach(mount) }
        let candidate = URL(fileURLWithPath: mount).appendingPathComponent("Swoop.app")
        guard fm.fileExists(atPath: candidate.path) else { return .failure(Failure(message: "The disk image has no Swoop.app.")) }

        // Verify everything before touching the installed copy.
        let info = NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        let codesignOK = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidate.path]).status == 0
            && satisfiesRequirement(candidate, bundleID: bundleID, team: team)
        let gatekeeperOK = run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path]).status == 0
        if let problem = UpdatePolicy.verify(expectedVersion: expected, bundleVersion: info?["CFBundleShortVersionString"] as? String,
                                             expectedBundleID: bundleID, bundleID: info?["CFBundleIdentifier"] as? String,
                                             runningTeamID: team, candidateTeamID: teamID(at: candidate),
                                             codesignOK: codesignOK, gatekeeperOK: gatekeeperOK) {
            return .failure(Failure(message: problem))
        }

        let parent = dest.deletingLastPathComponent()
        let token = UUID().uuidString.prefix(8)
        let staged = parent.appendingPathComponent(".Swoop-update-\(token).app")
        let previous = parent.appendingPathComponent(".Swoop-previous-\(token).app")
        let helper = work.appendingPathComponent("relaunch.sh")
        do { try relaunchScript.write(to: helper, atomically: true, encoding: .utf8) } catch {
            return .failure(Failure(message: "Couldn't prepare the relaunch."))
        }

        switch location {
        case .writable:
            guard run("/usr/bin/ditto", [candidate.path, staged.path]).status == 0 else {
                try? fm.removeItem(at: staged)
                return .failure(Failure(message: "Couldn't copy the new version next to the old one."))
            }
            run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])
            guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]).status == 0 else {
                try? fm.removeItem(at: staged)
                return .failure(Failure(message: "The copied update failed its signature check."))
            }
            // Atomic swap: afterwards `dest` is the new version and `staged` holds the old one.
            guard renamex_np(staged.path, dest.path, renameSwap) == 0 else {
                try? fm.removeItem(at: staged)
                return .failure(Failure(message: "Couldn't swap in the new version (\(String(cString: strerror(errno))))."))
            }
            if rename(staged.path, previous.path) != 0 {
                return .success(Relaunch(version: expected.description, appPath: dest.path, previousCopy: staged.path, helperScript: helper.path))
            }
            return .success(Relaunch(version: expected.description, appPath: dest.path, previousCopy: previous.path, helperScript: helper.path))

        case .needsAdmin:
            // One password prompt: copy, check, swap with rollback, give the new copy the old
            // copy's owner, and move the old copy to the user's Trash.
            let attrs = try? fm.attributesOfItem(atPath: dest.path)
            let uid = (attrs?[.ownerAccountID] as? NSNumber)?.intValue ?? Int(getuid())
            let gid = (attrs?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? Int(getgid())
            let trash = (NSHomeDirectory() as NSString).appendingPathComponent(".Trash/Swoop \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "old") (previous) \(token).app")
            let q = shellQuote
            let cmd = [
                "/usr/bin/ditto \(q(candidate.path)) \(q(staged.path))",
                "{ /usr/bin/xattr -dr com.apple.quarantine \(q(staged.path)) || true; }",
                "/usr/bin/codesign --verify --deep --strict \(q(staged.path))",
                "/usr/sbin/chown -R \(uid):\(gid) \(q(staged.path))",
                "{ /bin/mv \(q(dest.path)) \(q(previous.path)) && /bin/mv \(q(staged.path)) \(q(dest.path)) || { [ -e \(q(dest.path)) ] || /bin/mv \(q(previous.path)) \(q(dest.path)); false; }; }",
            ].joined(separator: " && ")
                + " && { /bin/mv \(q(previous.path)) \(q(trash)) && /usr/sbin/chown -R \(getuid()) \(q(trash)) || true; }"
                + " || { /bin/rm -rf \(q(staged.path)); exit 1; }"
            let (ok, out) = Shell.runAsAdmin(cmd, prompt: "Swoop wants to install version \(expected).")
            if !ok {
                if out.contains("-128") || out.localizedCaseInsensitiveContains("cancel") { return .failure(Failure(message: cancelledMessage)) }
                return .failure(Failure(message: "Installing with administrator rights failed."))
            }
            return .success(Relaunch(version: expected.description, appPath: dest.path, previousCopy: nil, helperScript: helper.path))

        case .unsupported(let why):
            return .failure(Failure(message: why))
        }
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Only ever removes a hidden ".Swoop-previous-…app" / ".Swoop-update-…app" next to this app.
    static func removePreviousCopy(_ path: String) {
        guard !path.isEmpty else { return }
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        guard name.hasPrefix(".Swoop-previous-") || name.hasPrefix(".Swoop-update-"), name.hasSuffix(".app"),
              parent == (Bundle.main.bundlePath as NSString).deletingLastPathComponent,
              FileManager.default.fileExists(atPath: path) else { return }
        if (try? FileManager.default.removeItem(atPath: path)) == nil {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
    }

    /// Waits for the old process to quit, opens the new copy and, if it isn't running ten
    /// seconds later, puts the previous copy back and opens that instead.
    static let relaunchScript = """
    #!/bin/sh
    PID="$1"; APP="$2"; OLD="$3"
    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.2; i=$((i+1)); done
    /usr/bin/open "$APP" --args --swoop-updated
    sleep 10
    if ! /usr/bin/pgrep -f "$APP/Contents/MacOS/Swoop" >/dev/null 2>&1; then
      if [ -n "$OLD" ] && [ -d "$OLD" ]; then
        /bin/mv "$APP" "$APP.failed-update" && /bin/mv "$OLD" "$APP" && /bin/rm -rf "$APP.failed-update"
      fi
      /usr/bin/open "$APP"
    fi
    rm -rf "$(dirname "$0")"
    """
}
