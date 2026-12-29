// SPDX-License-Identifier: MIT
// Swoop: a free, open-source launcher + cleaner for macOS. https://swoopkey.com
import AppKit

// Design review: `Swoop --render-screenshots <dir>` renders the main views to PNGs and exits.
if let i = CommandLine.arguments.firstIndex(of: "--render-screenshots"), i + 1 < CommandLine.arguments.count {
    ScreenshotRenderer.run(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
