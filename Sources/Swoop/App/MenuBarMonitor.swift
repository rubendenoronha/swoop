// SPDX-License-Identifier: MIT
import AppKit
import ShieldCore
import SwoopCore

/// The optional Swoop item in the Mac menu bar (Settings › General › "Show Swoop in the menu
/// bar", off by default since 0.2.6). When it's on it shows the Swoop icon only: no CPU or
/// memory figures and no Shield counter. Without it, Swoop is reached with its hotkey or by
/// opening Swoop again from Finder, Launchpad or Spotlight (AppDelegate handles the reopen).
final class MenuBarMonitor: NSObject, NSMenuDelegate {
    static let shared = MenuBarMonitor()
    private var item: NSStatusItem?

    /// The Swoop serif "s" as a menu-bar template image (vector PDF from Resources/MenuBar, copied into
    /// the bundle by build-app.sh). Falls back to an SF Symbol when run outside the bundle (swift run).
    private static let statusImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "SwoopMenuBarTemplate", withExtension: "pdf"),
           let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 18, height: 18)
            img.isTemplate = true
            img.accessibilityDescription = "Swoop"
            return img
        }
        let img = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "Swoop")
            ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Swoop")
        img?.isTemplate = true
        return img
    }()

    func start() { refreshVisibility() }

    var isVisible: Bool { item != nil }

    /// Adds or removes the status item to match Settings. Icon only.
    func refreshVisibility() {
        guard Prefs.shared.showMenuBarIcon else {
            if let i = item { NSStatusBar.system.removeStatusItem(i) }
            item = nil
            return
        }
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.delegate = self
            i.menu = menu
            item = i
        }
        guard let b = item?.button else { return }
        b.image = Self.statusImage
        b.imagePosition = .imageOnly
        b.title = ""
        b.toolTip = "Swoop"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        handlers.removeAll()
        add(menu, "Open Swoop", key: "") { LauncherController.shared.show(mode: .root) }
        add(menu, "Clipboard History", key: "") { LauncherController.shared.show(mode: .clipboard) }
        add(menu, "Smart Scan…", key: "") { CleanerWindow.show(.smartScan, autoStart: true) }
        add(menu, "Uninstall an App…", key: "") { CleanerWindow.show(.uninstaller) }
        add(menu, "Space Lens…", key: "") { CleanerWindow.show(.spaceLens) }
        add(menu, "Restore Removed Items…", key: "") { CleanerWindow.show(.restore) }
        menu.addItem(.separator())
        let shield = ShieldController.shared
        if shield.config.enabled {
            if shield.config.isPaused(at: Date()) {
                add(menu, "Resume Ad Blocking", key: "") { shield.resume() }
            } else {
                add(menu, "Pause Ads for 5 Minutes", key: "") { shield.pause(minutes: 5) }
                add(menu, "Pause Ads for 1 Hour", key: "") { shield.pause(minutes: 60) }
            }
        } else {
            add(menu, "Turn On Swoop Shield", key: "") { shield.setEnabled(true) }
        }
        add(menu, "Swoop Shield…", key: "") { SettingsWindow.show(tab: .shield) }
        menu.addItem(.separator())
        add(menu, "Settings…", key: ",") { SettingsWindow.show(tab: .general) }
        add(menu, "Hide Menu Bar Icon", key: "") { Prefs.shared.showMenuBarIcon = false }
        add(menu, "Quit Swoop", key: "q") { NSApp.terminate(nil) }
    }

    private var handlers: [Int: () -> Void] = [:]

    private func add(_ menu: NSMenu, _ title: String, key: String, _ action: @escaping () -> Void) {
        let i = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: key)
        i.target = self
        i.tag = handlers.count + 1
        handlers[i.tag] = action
        menu.addItem(i)
    }

    @objc private func run(_ sender: NSMenuItem) { handlers[sender.tag]?() }
}
