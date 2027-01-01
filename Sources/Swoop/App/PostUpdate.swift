// SPDX-License-Identifier: MIT
import AppKit
import Combine
import ServiceManagement
import SwiftUI
import SwoopCore

/// Runs SwoopCore's PostUpdateCheck on the first launch of every new version (after the
/// built-in updater relaunches Swoop, or after the user drags in a new copy): fixes what it
/// can by itself, then shows "Swoop is updated and ready — press ⌥Space" once, or the
/// fix-it sheet when something still needs the user.
final class PostUpdateChecker: ObservableObject {
    static let shared = PostUpdateChecker()

    @Published private(set) var outcome: PostUpdateCheck.Outcome = .ready
    /// Set by the screenshot renderer.
    var previewOutcome: PostUpdateCheck.Outcome? { didSet { if let o = previewOutcome { outcome = o } } }
    private(set) var isUpdateLaunch = false
    private let defaults = UserDefaults.standard

    var currentVersion: String { previewVersion ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    var previewVersion: String?
    var hotkeyDisplay: String { HotkeyTrigger.parse(Prefs.shared.launcherHotkey)?.display ?? "your hotkey" }

    private init() {}

    /// Called first thing at launch, before BackgroundKeeper starts.
    @discardableResult
    func prepare() -> Bool {
        let v = currentVersion
        isUpdateLaunch = PostUpdateCheck.isUpdateLaunch(currentVersion: v, lastRunVersion: defaults.string(forKey: PostUpdateCheck.lastRunVersionKey),
                                                        onboardingDone: Prefs.shared.onboardingDone)
        if !Prefs.shared.onboardingDone {
            // A fresh install: the welcome screen sets everything up.
            defaults.set(v, forKey: PostUpdateCheck.lastRunVersionKey)
        }
        if isUpdateLaunch {
            // The fix-it sheet covers login-item approval; don't also show the separate alert.
            defaults.set(v, forKey: "loginApprovalNotifiedVersion")
        }
        return isUpdateLaunch
    }

    /// A few seconds after launch, once hotkeys and the login item had their first go.
    func runAfterLaunch() {
        guard isUpdateLaunch else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.run() }
    }

    func run() {
        for action in PostUpdateCheck.actions(for: facts()) { apply(action) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self else { return }
            BackgroundKeeper.shared.check()
            let o = PostUpdateCheck.outcome(for: self.facts())
            self.outcome = o
            let v = self.currentVersion
            self.defaults.set(v, forKey: PostUpdateCheck.lastRunVersionKey)
            switch o {
            case .ready:
                if PostUpdateCheck.shouldConfirm(o, currentVersion: v, confirmedVersion: self.defaults.string(forKey: PostUpdateCheck.confirmedVersionKey)) {
                    self.defaults.set(v, forKey: PostUpdateCheck.confirmedVersionKey)
                    Notifier.show(PostUpdateCheck.readyMessage(hotkeyDisplay: self.hotkeyDisplay))
                }
            case .needsAttention:
                PostUpdateSheet.show()
            }
        }
    }

    /// Re-evaluates (the sheet calls this every couple of seconds while it's open).
    func refresh() {
        guard previewOutcome == nil else { return }
        BackgroundKeeper.shared.check()
        let o = PostUpdateCheck.outcome(for: facts())
        if o != outcome { outcome = o }
    }

    func facts() -> PostUpdateCheck.Facts {
        let raw = Prefs.shared.launcherHotkey
        let trigger = HotkeyTrigger.parse(raw)
        var conflict: String?
        var needsAX = false
        switch trigger {
        case .combo(let s)?: conflict = SystemHotkeys.conflict(for: s)
        case .doubleTap?: needsAX = !Permissions.accessibility
        case nil: break
        }
        let keepsRunning = NSApp.delegate?.applicationShouldTerminateAfterLastWindowClosed?(NSApp) == false
        return PostUpdateCheck.Facts(launcherTrigger: raw, launcherTriggerValid: trigger != nil,
                                     launcherRegistered: HotKeyCenter.shared.launcherRegistered,
                                     launcherError: HotKeyCenter.shared.launcherFailure, systemConflict: conflict,
                                     needsAccessibility: needsAX, wantsOpenAtLogin: Prefs.shared.openAtLogin,
                                     loginItem: BackgroundKeeper.loginItemState, appNapBlocked: BackgroundKeeper.shared.appNapBlocked,
                                     keepsRunningWithoutWindows: keepsRunning)
    }

    func apply(_ action: PostUpdateCheck.Action) {
        switch action {
        case .restoreDefaultHotkey: useDefaultHotkey()
        case .reregisterHotkeys: HotKeyCenter.shared.reload()
        case .registerLoginItem:
            do { try SMAppService.mainApp.register() } catch { NSLog("Swoop: post-update login item: \(error.localizedDescription)") }
        case .blockAppNap: BackgroundKeeper.shared.ensureKeepAlive()
        }
    }

    func useDefaultHotkey() {
        Prefs.shared.launcherHotkey = PostUpdateCheck.defaultLauncherHotkey   // didSet re-registers
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refresh() }
    }
}

// MARK: - Fix-it sheet

enum PostUpdateSheet {
    private static var window: NSWindow?

    static func show() {
        LauncherController.shared.hide(restoreFocus: false)
        let w = window ?? make()
        NSApp.activate(ignoringOtherApps: true)
        w.center()
        w.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }

    private static func make() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 420), styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.title = "Finish setting up Swoop"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PostUpdateView(checker: PostUpdateChecker.shared, onDone: { close() }))
        w.setContentSize(w.contentView?.fittingSize ?? NSSize(width: 500, height: 420))
        window = w
        return w
    }
}

struct PostUpdateView: View {
    @ObservedObject var checker: PostUpdateChecker
    var onDone: () -> Void
    @ObservedObject private var prefs = Prefs.shared
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var issues: [PostUpdateCheck.Issue] {
        if case .needsAttention(let i) = checker.outcome { return i }
        return []
    }
    private var hotkeyIssue: PostUpdateCheck.Issue? {
        issues.first {
            switch $0 {
            case .hotkeyMissing, .hotkeyNotWorking, .hotkeyConflictsWithSystem, .hotkeyNeedsAccessibility: return true
            default: return false
            }
        }
    }
    private var loginIssue: PostUpdateCheck.Issue? {
        issues.first { $0 == .loginItemNeedsApproval || $0 == .loginItemUnavailable }
    }
    private var defaultDisplay: String { HotkeyTrigger.parse(PostUpdateCheck.defaultLauncherHotkey)?.display ?? "⌥Space" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Finish setting up Swoop \(checker.currentVersion)").font(.system(size: 19, weight: .bold))
                    Text(issues.isEmpty ? "Everything is working again."
                                        : "Swoop was updated. Fix this so it opens from anywhere and keeps running in the background.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            if let issue = hotkeyIssue {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        SymbolTile(symbol: "keyboard", tint: .orange, size: 28)
                        Text("Open Swoop hotkey").font(.headline)
                        Spacer()
                    }
                    Text(text(for: issue)).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        HotkeyRecorder(actionID: HotKeyCenter.launcherID, title: "Open Swoop", allowsClear: false)
                        if prefs.launcherHotkey != PostUpdateCheck.defaultLauncherHotkey {
                            Button("Use \(defaultDisplay)") { checker.useDefaultHotkey() }.buttonStyle(.secondary)
                        }
                        if issue == .hotkeyNeedsAccessibility {
                            Button("Open Accessibility Settings") { Permissions.openAccessibilitySettings() }.buttonStyle(.secondary)
                        }
                    }
                }.card(padding: 14)
            }

            if let issue = loginIssue {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        SymbolTile(symbol: "power.circle", tint: .orange, size: 28)
                        Text("Open at login").font(.headline)
                        Spacer()
                        Text(issue == .loginItemNeedsApproval ? "Needs your OK" : "Not available").font(.caption).foregroundColor(.orange)
                    }
                    Text(issue == .loginItemNeedsApproval
                         ? "macOS needs your OK before Swoop can start by itself. Switch Swoop on in System Settings › General › Login Items."
                         : "macOS can't add this copy of Swoop to Login Items. Move Swoop to your Applications folder and open it from there.")
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    if issue == .loginItemNeedsApproval {
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.secondary)
                    } else {
                        Button("Show Swoop in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.buttonStyle(.secondary)
                    }
                }.card(padding: 14)
            }

            if issues.contains(.backgroundNotKeptAlive) {
                HStack(spacing: 10) {
                    SymbolTile(symbol: "moon.zzz", tint: .orange, size: 28)
                    Text("Keep Swoop running in the background").font(.headline)
                    Spacer()
                    Button("Fix") { BackgroundKeeper.shared.ensureKeepAlive(); checker.refresh() }.buttonStyle(.secondary)
                }.card(padding: 14)
            }

            if issues.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green).font(.system(size: 20))
                    Text("All set. Press \(checker.hotkeyDisplay) to open Swoop.").font(.headline)
                }.card(padding: 14)
            }

            HStack {
                Spacer()
                if !issues.isEmpty { Button("Later") { onDone() }.buttonStyle(.secondary) }
                Button("Done") { onDone() }.buttonStyle(.primary)
            }
        }
        .padding(24)
        .frame(width: 500)
        .background(Theme.pageBackground)
        .tint(Theme.dusk)
        .onReceive(tick) { _ in checker.refresh() }
    }

    private func text(for issue: PostUpdateCheck.Issue) -> String {
        switch issue {
        case .hotkeyMissing: return "Swoop has no hotkey. Record one, or use \(defaultDisplay)."
        case .hotkeyConflictsWithSystem(let why): return why
        case .hotkeyNeedsAccessibility: return "A double-tapped key needs Accessibility so Swoop can see it in other apps. Allow it, or record a key combination instead."
        case .hotkeyNotWorking(let why): return "Your hotkey doesn't open Swoop right now. \(why) Click the field and press a new combination."
        default: return ""
        }
    }
}
