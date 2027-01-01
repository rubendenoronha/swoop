// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import SwoopCore

/// `Swoop --render-screenshots <dir>`: draws the main views with sample data into PNGs
/// (light mode, 2x) for design review in CI. Starts none of Swoop's background services.
enum ScreenshotRenderer {
    static func run(to dir: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Never hang CI.
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { print("screenshots: timed out"); exit(3) }
        let args = CommandLine.arguments
        let only = args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        DispatchQueue.main.async {
            if let name = only {
                // Child process: one shot.
                guard let shot = shots().first(where: { $0.name == name }) else { exit(4) }
                exit(render(shot.view, size: shot.size, to: dir.appendingPathComponent(shot.name + ".png"), settle: shot.settle) ? 0 : 1)
            }
            // Parent: each shot in its own process, so one crashing view can't take the rest down.
            var failed: [String] = []
            let me = Bundle.main.executableURL ?? URL(fileURLWithPath: args[0])
            for shot in shots() {
                let p = Process()
                p.executableURL = me
                p.arguments = ["--render-screenshots", dir.path, "--only", shot.name]
                do { try p.run() } catch { failed.append(shot.name); continue }
                p.waitUntilExit()
                if p.terminationStatus != 0 { failed.append(shot.name); print("screenshots: \(shot.name) FAILED (status \(p.terminationStatus))") }
            }
            print("screenshots: \(shots().count - failed.count) written to \(dir.path); failed: \(failed)")
            exit(failed.isEmpty ? 0 : 1)
        }
        app.run()
        exit(0)
    }

    struct Shot {
        let name: String
        let size: NSSize
        var settle: TimeInterval = 0.8
        let view: AnyView
    }

    // MARK: Sample data

    private static let home = NSHomeDirectory()

    private static func item(_ path: String, _ size: Int64, _ group: String, selected: Bool = true, detail: String = "") -> CleanItem {
        CleanItem(url: URL(fileURLWithPath: home + "/" + path), size: size, group: group,
                  note: SafetyNotes.leftover, selected: selected, detail: detail)
    }

    private static func cleaner(_ module: CleanerModule, _ setup: (CleanerState) -> Void = { _ in }) -> AnyView {
        let s = CleanerState()
        s.module = module
        setup(s)
        return AnyView(CleanerRoot(state: s).frame(width: 860, height: 580))
    }

    private static func sampleTree() -> DiskNode {
        func dir(_ name: String, _ kids: [DiskNode]) -> DiskNode {
            DiskNode(name: name, path: home + "/" + name, size: kids.reduce(0) { $0 + $1.size }, isDirectory: true, children: kids)
        }
        func file(_ name: String, _ gb: Double) -> DiskNode {
            DiskNode(name: name, path: home + "/" + name, size: Int64(gb * 1_000_000_000), isDirectory: false)
        }
        return dir("you", [
            dir("Library", [dir("Developer", [file("Xcode", 18), file("CoreSimulator", 9)]), file("Caches", 6.4), file("Containers", 4.2), file("Mail", 2.1)]),
            dir("Movies", [file("Final Cut Library", 22), file("Screen Recordings", 4)]),
            dir("Documents", [dir("Projects", [file("swoop", 1.2), file("site", 0.6)]), file("Scans", 2.4), file("Tax", 0.8)]),
            dir("Downloads", [file("macOS Installer.dmg", 13), file("Fonts.zip", 1.1), file("Old Photos.zip", 3.2)]),
            dir("Pictures", [file("Photos Library", 14)]),
            dir("Music", [file("Music Library", 5.5)]),
            file("Desktop", 1.6),
        ])
    }

    private static let longClip: String = {
        var s = "Swoop 0.2.6 — meeting notes (full transcript)\n\n"
        for i in 1...1800 {
            s += "\(i). Clipboard history now keeps every character of long copies; the list shows a short preview and paste uses the whole text.\n"
        }
        return s + "\nEND OF NOTES"
    }()

    static func shots() -> [Shot] {
        var out: [Shot] = []

        // Smart Scan results
        out.append(Shot(name: "01-smart-scan", size: NSSize(width: 860, height: 580), view: cleaner(.smartScan) { s in
            let m = s.smartScan
            m.items = [
                item("Library/Caches/com.spotify.client", 1_240_000_000, "User caches"),
                item("Library/Caches/Google/Chrome", 890_000_000, "User caches"),
                item("Library/Logs/DiagnosticReports", 120_000_000, "Logs"),
                item("Library/Developer/Xcode/DerivedData", 6_300_000_000, "Xcode"),
                item("Downloads/Untitled.crdownload", 48_000_000, "Unfinished downloads"),
            ]
            m.done = true
            m.updates = 3
            m.largeCount = 4
            m.largeBytes = 31_000_000_000
            m.review = 1
        }))
        out.append(Shot(name: "02-smart-scan-start", size: NSSize(width: 860, height: 580), view: cleaner(.smartScan)))

        // Uninstaller with leftovers and the sticky Uninstall button
        out.append(Shot(name: "03-uninstaller", size: NSSize(width: 860, height: 580), view: cleaner(.uninstaller) { s in
            let m = s.uninstaller
            m.loaded = true
            m.iconOverride = NSWorkspace.shared.icon(for: .applicationBundle)
            let names = ["Figma", "Notion", "Slack", "Spotify", "Visual Studio Code", "Zoom", "Discord", "Raycast", "Arc"]
            m.apps = names.map { InstalledApp(name: $0, path: "/Applications/\($0).app", bundleID: "com.example.\($0.lowercased())") }
            for (i, a) in m.apps.enumerated() { m.sizes[a.path] = Int64(120 + i * 73) * 1_000_000 }
            let spotify = m.apps[3]
            m.selectedPath = spotify.path
            m.target = UninstallTarget(app: spotify, identity: AppIdentity(bundleID: "com.spotify.client", name: "Spotify"), items: [
                CleanItem(url: URL(fileURLWithPath: spotify.path), size: 412_000_000, group: "Application", note: "The app itself.", selected: true),
                item("Library/Application Support/Spotify", 2_310_000_000, "Application Support", detail: "Matched by bundle ID"),
                item("Library/Caches/com.spotify.client", 1_240_000_000, "Caches", detail: "Matched by bundle ID"),
                item("Library/Preferences/com.spotify.client.plist", 12_000, "Preferences", detail: "Matched by bundle ID"),
                item("Library/Saved Application State/com.spotify.client.savedState", 84_000, "Saved Application State", detail: "Matched by bundle ID"),
                item("Library/HTTPStorages/com.spotify.client", 3_200_000, "HTTPStorages", detail: "Matched by bundle ID"),
            ])
        }))

        // Space Lens
        out.append(Shot(name: "04-space-lens", size: NSSize(width: 860, height: 580), view: cleaner(.spaceLens) { s in
            s.spaceLens.stack = [sampleTree()]
            s.spaceLens.selectedPath = home + "/Movies"
        }))

        // Clipboard history with a long item
        ClipboardManager.shared.addForPreview("https://swoopkey.com/download", sourceApp: "Safari")
        ClipboardManager.shared.addForPreview("brew install --cask swoop", sourceApp: "Terminal")
        ClipboardManager.shared.addForPreview(longClip, sourceApp: "Notes")
        let lm = LauncherModel()
        lm.enter(.clipboard, query: "")
        lm.selection = 0
        out.append(Shot(name: "05-clipboard-history", size: NSSize(width: 760, height: 480), settle: 1.5, view: AnyView(
            LauncherView(model: lm)
                .background(VisualEffectBackground(material: .popover))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )))

        // Settings › General with the background status rows
        BackgroundKeeper.shared.previewHealth = BackgroundHealth(wantsOpenAtLogin: true, loginItem: .enabled, launcherHotkeyRegistered: true)
        let st = SettingsState()
        st.tab = .general
        out.append(Shot(name: "06-settings-general", size: NSSize(width: 820, height: 580), view: AnyView(SettingsRoot(state: st).frame(width: 820, height: 580))))
        let sh = SettingsState()
        sh.tab = .clipboard
        out.append(Shot(name: "07-settings-clipboard", size: NSSize(width: 820, height: 580), view: AnyView(SettingsRoot(state: sh).frame(width: 820, height: 580))))

        // 0.2.7: Settings › General › Updates (a newer version found), tall enough to show the section.
        UpdateController.shared.preview(status: .available("0.2.8"), lastCheck: Date().addingTimeInterval(-120),
                                        available: "0.2.8", version: "0.2.7")
        let su = SettingsState()
        su.tab = .general
        out.append(Shot(name: "08-settings-updates", size: NSSize(width: 820, height: 860), view: AnyView(SettingsRoot(state: su).frame(width: 820, height: 860))))

        // 0.2.7: the post-update fix-it sheet (hotkey taken by another app, login item needs approval).
        let checker = PostUpdateChecker.shared
        checker.previewVersion = "0.2.7"
        checker.previewOutcome = .needsAttention([.hotkeyNotWorking("⌥Space is already used by another app."), .loginItemNeedsApproval])
        out.append(Shot(name: "09-post-update-fixit", size: NSSize(width: 500, height: 470), view: AnyView(
            PostUpdateView(checker: checker, onDone: {}).frame(width: 500, height: 470, alignment: .top).background(Theme.pageBackground)
        )))

        // Every sidebar page renders (proves each item switches to its own page).
        for m in CleanerModule.allCases where ![.smartScan, .uninstaller, .spaceLens].contains(m) {
            out.append(Shot(name: "nav-\(m.rawValue)", size: NSSize(width: 860, height: 580), settle: 0.5, view: cleaner(m) { s in
                if m == .junk {
                    s.junk.scanned = true
                    s.junk.items = [item("Library/Caches/com.spotify.client", 1_240_000_000, "User caches"),
                                    item("Library/Logs/DiagnosticReports", 120_000_000, "Logs")]
                }
            }))
        }
        return out
    }

    // MARK: Rendering

    @discardableResult
    static func render(_ view: AnyView, size: NSSize, to url: URL, settle: TimeInterval) -> Bool {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .light))
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.backgroundColor = .windowBackgroundColor
        w.contentView = host
        w.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        host.layoutSubtreeIfNeeded()
        host.display()

        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        var method = "cacheDisplay"
        if looksBlank(rep), let layer = host.layer, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: scale, y: scale)
            layer.render(in: ctx.cgContext)
            NSGraphicsContext.restoreGraphicsState()
            method = "layer.render"
        }
        w.orderOut(nil)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do { try png.write(to: url) } catch { print("screenshots: \(error)"); return false }
        print("screenshots: \(url.lastPathComponent) (\(method))")
        return true
    }

    /// True when every sampled pixel is the same colour (nothing was drawn).
    private static func looksBlank(_ rep: NSBitmapImageRep) -> Bool {
        guard let first = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) else { return true }
        for i in 0..<40 {
            let x = (i * 97) % rep.pixelsWide, y = (i * 61) % rep.pixelsHigh
            if let c = rep.colorAt(x: x, y: y), c != first { return false }
        }
        return true
    }
}
