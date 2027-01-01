// SPDX-License-Identifier: MIT
import AppKit
import Combine
import ServiceManagement
import SwoopCore

/// Keeps Swoop "always on in the background": opens at login (SMAppService), never quits
/// or naps on its own, and keeps the global hotkeys registered across sleep, wake, screen
/// and session changes. A light self-check runs every couple of minutes and after each of
/// those events; Settings › General shows the result (BackgroundHealth in SwoopCore).
final class BackgroundKeeper: ObservableObject {
    static let shared = BackgroundKeeper()

    @Published private(set) var health = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .notRegistered,
                                                          launcherHotkeyRegistered: false)
    /// Set by the screenshot renderer so Settings shows a typical healthy Mac.
    var previewHealth: BackgroundHealth? { didSet { if let h = previewHealth { health = h } } }

    private var activity: NSObjectProtocol?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var pendingCheck: DispatchWorkItem?
    private var triedRegisterThisLaunch = false
    private var started = false

    private init() {}

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        ensureKeepAlive()

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleCheck(reloadHotkeys: true)
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCheck(reloadHotkeys: true)
        })
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                                             object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCheck(reloadHotkeys: true)
        })

        applyLoginItem(userInitiated: false)
        // At login the window server and accessibility can come up after us: check again soon.
        for delay in [3.0, 20.0, 60.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.check() }
        }
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check()
    }

    /// App Nap and automatic termination are held off (see ensureKeepAlive).
    var appNapBlocked: Bool { activity != nil }

    /// An accessory app with no windows is exactly what macOS likes to quit or nap.
    func ensureKeepAlive() {
        guard activity == nil else { return }
        let info = ProcessInfo.processInfo
        info.disableAutomaticTermination("Swoop listens for its hotkey")
        info.disableSuddenTermination()
        activity = info.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .automaticTerminationDisabled],
                                      reason: "Swoop listens for its global hotkey")
    }

    // MARK: Login item

    static var loginItemState: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        default: return .notRegistered
        }
    }

    /// Makes SMAppService match the Open at login preference. Registers on every launch
    /// while the preference is on and macOS doesn't have Swoop enabled.
    func applyLoginItem(userInitiated: Bool) {
        guard previewHealth == nil else { return }
        let service = SMAppService.mainApp
        do {
            if Prefs.shared.openAtLogin {
                if service.status != .enabled && (userInitiated || !triedRegisterThisLaunch) {
                    triedRegisterThisLaunch = true
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            NSLog("Swoop: open at login: \(error.localizedDescription)")
        }
        if Prefs.shared.openAtLogin && service.status == .requiresApproval {
            notifyApprovalOnce(force: userInitiated)
        }
        check()
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Tells the user once per version (or when they just switched it on) that macOS wants approval.
    private func notifyApprovalOnce(force: Bool) {
        let key = "loginApprovalNotifiedVersion"
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        guard force || UserDefaults.standard.string(forKey: key) != v else { return }
        UserDefaults.standard.set(v, forKey: key)
        DispatchQueue.main.async {
            if Actions.confirm("Let Swoop open at login",
                               "macOS needs your OK before Swoop can start by itself. Switch Swoop on in System Settings › General › Login Items.",
                               ok: "Open Login Items") {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }

    // MARK: Self-check

    func scheduleCheck(reloadHotkeys: Bool) {
        pendingCheck?.cancel()
        let w = DispatchWorkItem { [weak self] in
            if reloadHotkeys { HotKeyCenter.shared.reload() }
            self?.check()
        }
        pendingCheck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    /// Gathers the facts, applies the fixes BackgroundHealth asks for, publishes the result.
    func check() {
        if let p = previewHealth { health = p; return }
        let hk = HotKeyCenter.shared
        var h = BackgroundHealth(wantsOpenAtLogin: Prefs.shared.openAtLogin, loginItem: Self.loginItemState,
                                 launcherHotkeyRegistered: hk.launcherRegistered, launcherHotkeyError: hk.launcherFailure,
                                 launcherHasHotkey: Prefs.shared.trigger(for: HotKeyCenter.launcherID) != nil)
        for fix in h.fixes {
            switch fix {
            case .reregisterHotkeys:
                // Not while the user is recording a new hotkey; and at most every 30 s.
                if Date().timeIntervalSince(hk.lastReload) > 30 { hk.reload() }
            case .registerLoginItem:
                if !triedRegisterThisLaunch {
                    triedRegisterThisLaunch = true
                    try? SMAppService.mainApp.register()
                }
            case .adoptSystemLoginSetting:
                // Switched on in System Settings by the user: follow it without re-registering.
                if !Prefs.shared.openAtLogin { Prefs.shared.openAtLoginQuietly(true) }
            case .askForApproval:
                break   // shown in Settings; notified once per version by applyLoginItem
            }
        }
        h = BackgroundHealth(wantsOpenAtLogin: Prefs.shared.openAtLogin, loginItem: Self.loginItemState,
                             launcherHotkeyRegistered: hk.launcherRegistered, launcherHotkeyError: hk.launcherFailure,
                             launcherHasHotkey: Prefs.shared.trigger(for: HotKeyCenter.launcherID) != nil)
        if h != health { health = h }
    }

    // MARK: Launch context

    /// True when macOS opened Swoop at login (rather than the user opening it).
    static var launchedAtLogin: Bool {
        var flag = false
        // 'oapp' open-application event whose 'prdt' property is 'lgit' (launched as a login item).
        if let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == 0x6F61_7070,
           e.paramDescriptor(forKeyword: 0x7072_6474)?.enumCodeValue == 0x6C67_6974 {
            flag = true
        }
        return LaunchContext.isLoginLaunch(launchedAsLoginItem: flag, systemUptime: ProcessInfo.processInfo.systemUptime)
    }
}

