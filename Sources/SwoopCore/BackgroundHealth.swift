// SPDX-License-Identifier: MIT
import Foundation

/// Mirrors ServiceManagement's SMAppService.Status so the logic below is testable anywhere.
public enum LoginItemState: String, Equatable {
    case enabled, requiresApproval, notRegistered, notFound
}

/// Swoop's "always on in the background" self-check: is the hotkey live, will Swoop open at
/// login, and what should be done about it. The app gathers the facts; this decides.
public struct BackgroundHealth: Equatable {
    public enum Fix: Equatable {
        /// Ask macOS to open Swoop at login (SMAppService.mainApp.register()).
        case registerLoginItem
        /// macOS needs the user to switch Swoop on in System Settings › General › Login Items.
        case askForApproval
        /// The user switched Swoop on in System Settings themselves: follow that.
        case adoptSystemLoginSetting
        /// The Open Swoop hotkey isn't registered: register every hotkey again.
        case reregisterHotkeys
    }

    public var wantsOpenAtLogin: Bool
    public var loginItem: LoginItemState
    /// The Open Swoop hotkey is live (a registered combo, or a double-tap monitor).
    public var launcherHotkeyRegistered: Bool
    /// Why macOS refused the hotkey (another app owns it…), if it did.
    public var launcherHotkeyError: String?
    /// The launcher has a hotkey at all (it always should).
    public var launcherHasHotkey: Bool

    public init(wantsOpenAtLogin: Bool, loginItem: LoginItemState, launcherHotkeyRegistered: Bool,
                launcherHotkeyError: String? = nil, launcherHasHotkey: Bool = true) {
        self.wantsOpenAtLogin = wantsOpenAtLogin
        self.loginItem = loginItem
        self.launcherHotkeyRegistered = launcherHotkeyRegistered
        self.launcherHotkeyError = launcherHotkeyError
        self.launcherHasHotkey = launcherHasHotkey
    }

    public var fixes: [Fix] {
        var out: [Fix] = []
        switch (wantsOpenAtLogin, loginItem) {
        case (true, .notRegistered), (true, .notFound): out.append(.registerLoginItem)
        case (true, .requiresApproval): out.append(.askForApproval)
        case (false, .enabled): out.append(.adoptSystemLoginSetting)
        default: break
        }
        if launcherHasHotkey && !launcherHotkeyRegistered { out.append(.reregisterHotkeys) }
        return out
    }

    /// Everything needed for "press the hotkey after a restart and Swoop opens".
    public var isHealthy: Bool {
        launcherHotkeyRegistered && (!wantsOpenAtLogin || loginItem == .enabled)
    }

    /// Settings › General › Background rows.
    public var runningText: String {
        if launcherHotkeyRegistered { return "Yes" }
        if let e = launcherHotkeyError { return "Yes, but the hotkey isn't working: \(e)" }
        return "Yes, but the hotkey isn't registered yet"
    }

    public var openAtLoginText: String {
        switch (wantsOpenAtLogin, loginItem) {
        case (_, .enabled): return "On"
        case (true, .requiresApproval): return "Needs approval"
        case (true, .notFound): return "Can't register (move Swoop to Applications)"
        case (true, .notRegistered): return "Turning on…"
        case (false, _): return "Off"
        }
    }
}

public enum LaunchContext {
    /// True when Swoop was most likely started by macOS at login rather than by the user:
    /// macOS said so in the open event, or the Mac only just started.
    public static func isLoginLaunch(launchedAsLoginItem: Bool, systemUptime: TimeInterval,
                                     threshold: TimeInterval = 180) -> Bool {
        launchedAsLoginItem || systemUptime < threshold
    }
}

/// One-time preference migrations, keyed by the version that introduced them.
public enum PrefsMigration {
    public static let versionKey = "prefsMigrationVersion"
    /// 0.2.6: no menu bar item by default (and no CPU / memory / Shield counter text).
    public static let current = 26

    public struct Step: Equatable {
        public var set: [String: Bool]
        public var remove: [String]
    }

    /// What to change for a user whose defaults were last migrated at `from`.
    public static func steps(from: Int) -> Step? {
        guard from < current else { return nil }
        return Step(set: ["showMenuBarIcon": false, "shieldMenuBarCounter": false],
                    remove: ["showMenuBarMonitor", "menuBarShowsStats"])
    }

    /// Applies the steps to `defaults` and records the new version.
    public static func run(_ defaults: UserDefaults) {
        let from = defaults.integer(forKey: versionKey)
        if let s = steps(from: from) {
            for (k, v) in s.set { defaults.set(v, forKey: k) }
            for k in s.remove { defaults.removeObject(forKey: k) }
        }
        defaults.set(current, forKey: versionKey)
    }
}
