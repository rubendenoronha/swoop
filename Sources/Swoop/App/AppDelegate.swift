// SPDX-License-Identifier: MIT
import AppKit
import ShieldCore
import SwoopCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // No Dock icon. Set before anything can show a window so Swoop never flashes in the Dock.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let atLogin = BackgroundKeeper.launchedAtLogin
        let relaunchedByUpdater = CommandLine.arguments.contains("--swoop-updated")
        NSApp.setActivationPolicy(.accessory)
        // First launch of a new version? (Decided before anything else touches the settings.)
        let afterUpdate = PostUpdateChecker.shared.prepare()
        // Hotkeys first, before any window: launched hidden at login they must still work.
        HotKeyCenter.shared.reload()
        NSApp.mainMenu = makeMainMenu()
        ScriptCommands.shared.installExampleIfEmpty()
        ScriptCommands.shared.reload()          // also re-registers hotkeys (script bindings)
        BackgroundKeeper.shared.start()         // open at login, no app nap, re-register after wake
        ClipboardManager.shared.start()
        SnippetEngine.shared.refresh()
        MenuBarMonitor.shared.start()           // only if "Show Swoop in the menu bar" is on
        CleanupScheduler.shared.start()
        ShieldController.shared.start()
        ActiveUserPingService.shared.start()
        UpdateController.shared.start()         // daily check for a newer Swoop (can be switched off)
        DispatchQueue.global(qos: .utility).async { _ = Providers.scanApps() }
        if !Prefs.shared.onboardingDone {
            Onboarding.show()
        } else {
            // Post-update health check: "updated and ready" note, or the fix-it sheet.
            if afterUpdate { PostUpdateChecker.shared.runAfterLaunch() }
            if !atLogin && !relaunchedByUpdater {
                // Opened by hand (Finder, Launchpad, Spotlight): show something, since there is
                // no Dock icon and usually no menu bar icon.
                DispatchQueue.main.async { LauncherController.shared.show(mode: .root) }
            }
        }
    }

    /// Opening Swoop again while it runs (Finder, Launchpad, Spotlight, `open -a Swoop`)
    /// shows the launcher: the way back in when there's no Dock or menu bar icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Prefs.shared.onboardingDone { Onboarding.show() } else { LauncherController.shared.show(mode: .root) }
        BackgroundKeeper.shared.scheduleCheck(reloadHotkeys: !HotKeyCenter.shared.launcherRegistered)
        return false
    }

    /// Closing the last window never quits Swoop: it keeps running for its hotkey.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !HotKeyCenter.shared.launcherRegistered { BackgroundKeeper.shared.scheduleCheck(reloadHotkeys: true) }
    }

    /// Accessory apps still need an Edit menu for ⌘C/⌘V/⌘A in text fields.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Swoop", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Swoop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = win
        return main
    }

    @objc private func showAbout() { SettingsWindow.show(tab: .about) }
    @objc private func showSettings() { SettingsWindow.show(tab: .general) }
    @objc private func checkForUpdates() { UpdateController.shared.check(userInitiated: true) }
}
