// SPDX-License-Identifier: MIT
import Foundation

/// After every update (the first launch of a new version, whether the built-in updater
/// relaunched Swoop or the user dragged in a new copy), Swoop checks that the things that
/// make it "just work" survived: the Open Swoop hotkey is set and really registered, and
/// Swoop will keep running in the background and open at login. It fixes what it can by
/// itself, then shows either a brief "updated and ready" note (once per version) or a small
/// fix-it sheet. The app gathers the facts (PostUpdateChecker); this decides.
public enum PostUpdateCheck {
    public static let lastRunVersionKey = "lastRunVersion"
    public static let confirmedVersionKey = "postUpdateConfirmedVersion"
    public static let defaultLauncherHotkey = "opt+space"

    /// True on the first launch of a version different from the one that ran last.
    /// 0.2.6 and older never wrote `lastRunVersion`, so a Mac that finished setup but has no
    /// record is an update too (0.2.6 → 0.2.7). A brand-new install goes through the welcome
    /// screen instead.
    public static func isUpdateLaunch(currentVersion: String, lastRunVersion: String?, onboardingDone: Bool) -> Bool {
        guard onboardingDone else { return false }
        guard let last = lastRunVersion, !last.isEmpty else { return true }
        return last != currentVersion
    }

    public struct Facts: Equatable {
        /// The saved Open Swoop trigger text ("opt+space", "double:opt"…), nil or "" when none.
        public var launcherTrigger: String?
        /// The trigger parses into something Swoop can register.
        public var launcherTriggerValid: Bool
        public var launcherRegistered: Bool
        /// Why macOS refused it (another app owns it…).
        public var launcherError: String?
        /// An enabled macOS shortcut uses the same combo (it would never reach Swoop).
        public var systemConflict: String?
        /// A double-tap trigger without Accessibility can't see keys in other apps.
        public var needsAccessibility: Bool
        public var wantsOpenAtLogin: Bool
        public var loginItem: LoginItemState
        public var appNapBlocked: Bool
        public var keepsRunningWithoutWindows: Bool

        public init(launcherTrigger: String?, launcherTriggerValid: Bool, launcherRegistered: Bool, launcherError: String? = nil,
                    systemConflict: String? = nil, needsAccessibility: Bool = false, wantsOpenAtLogin: Bool,
                    loginItem: LoginItemState, appNapBlocked: Bool = true, keepsRunningWithoutWindows: Bool = true) {
            self.launcherTrigger = launcherTrigger; self.launcherTriggerValid = launcherTriggerValid
            self.launcherRegistered = launcherRegistered; self.launcherError = launcherError
            self.systemConflict = systemConflict; self.needsAccessibility = needsAccessibility
            self.wantsOpenAtLogin = wantsOpenAtLogin; self.loginItem = loginItem
            self.appNapBlocked = appNapBlocked; self.keepsRunningWithoutWindows = keepsRunningWithoutWindows
        }

        public var hasLauncherTrigger: Bool { !(launcherTrigger ?? "").isEmpty && launcherTriggerValid }
    }

    /// What Swoop does by itself, before looking again.
    public enum Action: Equatable {
        /// No (valid) Open Swoop hotkey at all: put back ⌥Space.
        case restoreDefaultHotkey
        /// Register every hotkey again (always, after an update).
        case reregisterHotkeys
        /// Ask macOS to open Swoop at login.
        case registerLoginItem
        /// Keep App Nap / automatic termination away.
        case blockAppNap
    }

    /// What's left for the user, shown in the fix-it sheet.
    public enum Issue: Equatable {
        /// The hotkey is set but doesn't work (reason from macOS, or "not registered").
        case hotkeyNotWorking(String)
        /// A macOS shortcut already uses the combo.
        case hotkeyConflictsWithSystem(String)
        /// Double-tap trigger needs Accessibility.
        case hotkeyNeedsAccessibility
        /// Still no hotkey (restoring ⌥Space didn't take).
        case hotkeyMissing
        /// macOS wants the user to switch Swoop on in Login Items.
        case loginItemNeedsApproval
        /// macOS can't find Swoop for Login Items (usually: not in Applications).
        case loginItemUnavailable
        /// Background keep-alive isn't in place (App Nap / termination).
        case backgroundNotKeptAlive
    }

    public enum Outcome: Equatable {
        case ready
        case needsAttention([Issue])
    }

    /// Fixes to apply straight away. Never overrides a hotkey the user chose: a chosen
    /// hotkey that fails goes to the sheet; only a missing or unreadable one is reset.
    public static func actions(for f: Facts) -> [Action] {
        var out: [Action] = []
        if !f.hasLauncherTrigger { out.append(.restoreDefaultHotkey) }
        out.append(.reregisterHotkeys)
        if f.wantsOpenAtLogin && (f.loginItem == .notRegistered || f.loginItem == .notFound) { out.append(.registerLoginItem) }
        if !f.appNapBlocked || !f.keepsRunningWithoutWindows { out.append(.blockAppNap) }
        return out
    }

    /// The verdict after the actions ran and the facts were gathered again.
    public static func outcome(for f: Facts) -> Outcome {
        var issues: [Issue] = []
        if !f.hasLauncherTrigger {
            issues.append(.hotkeyMissing)
        } else if let c = f.systemConflict {
            issues.append(.hotkeyConflictsWithSystem(c))
        } else if f.needsAccessibility {
            issues.append(.hotkeyNeedsAccessibility)
        } else if !f.launcherRegistered {
            issues.append(.hotkeyNotWorking(f.launcherError ?? "macOS didn't register it."))
        }
        if f.wantsOpenAtLogin {
            switch f.loginItem {
            case .requiresApproval: issues.append(.loginItemNeedsApproval)
            case .notFound: issues.append(.loginItemUnavailable)
            case .notRegistered: issues.append(.loginItemUnavailable)
            case .enabled: break
            }
        }
        if !f.appNapBlocked || !f.keepsRunningWithoutWindows { issues.append(.backgroundNotKeptAlive) }
        return issues.isEmpty ? .ready : .needsAttention(issues)
    }

    /// "Swoop is updated and ready — press ⌥Space", once per version.
    public static func shouldConfirm(_ o: Outcome, currentVersion: String, confirmedVersion: String?) -> Bool {
        o == .ready && confirmedVersion != currentVersion
    }

    public static func readyMessage(hotkeyDisplay: String) -> String {
        "Swoop is updated and ready — press \(hotkeyDisplay)"
    }
}
