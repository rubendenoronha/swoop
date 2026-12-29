// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import SwoopCore

enum CleanerModule: String, CaseIterable, Identifiable {
    case smartScan, junk, spaceLens, largeFiles, duplicates, uninstaller, loginItems, security, updates,
         maintenance, privacy, cloud, battery, restore

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartScan: return "Smart Scan"
        case .junk: return "System Junk"
        case .spaceLens: return "Space Lens"
        case .largeFiles: return "Large & Old Files"
        case .duplicates: return "Duplicates"
        case .uninstaller: return "Uninstaller"
        case .loginItems: return "Login Items"
        case .security: return "Security Check"
        case .updates: return "App Updates"
        case .maintenance: return "Maintenance"
        case .privacy: return "Privacy"
        case .cloud: return "Cloud Storage"
        case .battery: return "Battery Health"
        case .restore: return "Restore"
        }
    }

    /// One short line under the page title.
    var subtitle: String {
        switch self {
        case .smartScan: return "One scan for junk, threats, big files and updates."
        case .junk: return "Caches, logs and leftovers you won't miss."
        case .spaceLens: return "See what's taking up your disk."
        case .largeFiles: return "Big files you may not need any more."
        case .duplicates: return "Identical copies of the same file."
        case .uninstaller: return "Remove apps completely, leftovers included."
        case .loginItems: return "What starts when you log in."
        case .security: return "Adware, hijackers and suspicious background items."
        case .updates: return "Apps with a newer version available."
        case .maintenance: return "Standard macOS fixes, explained."
        case .privacy: return "Clear recent items and browsing traces."
        case .cloud: return "Your cloud storage at a glance."
        case .battery: return "Health, straight from the battery."
        case .restore: return "Put back anything Swoop removed."
        }
    }

    var symbol: String {
        switch self {
        case .smartScan: return "sparkles"
        case .junk: return "trash"
        case .spaceLens: return "circle.circle"
        case .largeFiles: return "doc.zipper"
        case .duplicates: return "doc.on.doc"
        case .uninstaller: return "xmark.app"
        case .loginItems: return "power"
        case .security: return "checkmark.shield"
        case .updates: return "arrow.down.app"
        case .maintenance: return "wrench.and.screwdriver"
        case .privacy: return "hand.raised"
        case .cloud: return "icloud"
        case .battery: return "battery.75"
        case .restore: return "arrow.uturn.backward"
        }
    }

    var section: String {
        switch self {
        case .smartScan: return ""
        case .junk, .spaceLens, .largeFiles, .duplicates, .cloud: return "Space"
        case .uninstaller, .updates, .loginItems: return "Apps"
        case .security, .privacy: return "Protection"
        case .maintenance, .battery, .restore: return "Health"
        }
    }

    static let sections = ["", "Space", "Apps", "Protection", "Health"]
}

/// Lives as long as the app: the selected page and every page's model, so switching
/// pages never loses a scan.
final class CleanerState: ObservableObject {
    @Published var module: CleanerModule = .smartScan
    @Published var autoStartToken = 0
    var autoStartModule: CleanerModule?
    @Published var pendingAppPath: String?

    let smartScan = SmartScanModel()
    let junk = JunkModel()
    let spaceLens = SpaceLensModel()
    let largeFiles = LargeFilesModel()
    let duplicates = DuplicatesModel()
    let uninstaller = UninstallerModel()
    let loginItems = LoginItemsModel()
    let security = SecurityModel()
    let updates = UpdatesModel()

    /// Takes the pending auto-start for `m`, if there is one.
    func consumeAutoStart(_ m: CleanerModule) -> Bool {
        guard autoStartModule == m else { return false }
        autoStartModule = nil
        return true
    }
}

enum CleanerWindow {
    static let state = CleanerState()
    static let defaultSize = NSSize(width: 860, height: 580)
    private static var window: NSWindow?
    private static let windowDelegate = CompactWindowDelegate(defaultSize: defaultSize)

    static func show(_ m: CleanerModule, autoStart: Bool = false, appPath: String? = nil) {
        LauncherController.shared.hide(restoreFocus: false)
        state.module = m
        if let p = appPath { state.pendingAppPath = p }
        if autoStart { state.autoStartModule = m; state.autoStartToken += 1 }
        let w = window ?? make()
        NSApp.activate(ignoringOtherApps: true)
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        CompactWindowDelegate.clamp(w, defaultSize: defaultSize)
        w.makeKeyAndOrderFront(nil)
    }

    private static func make() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: defaultSize),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Swoop"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 480)
        // Never full screen: a compact, centred tools window.
        w.collectionBehavior = [.fullScreenNone, .managed]
        w.delegate = windowDelegate
        w.contentView = NSHostingView(rootView: CleanerRoot(state: state))
        w.center()
        // New autosave name in 0.2.6 so a huge frame saved by older versions isn't restored.
        w.setFrameAutosaveName("SwoopCleanerWindow")
        CompactWindowDelegate.clamp(w, defaultSize: defaultSize)
        window = w
        return w
    }
}

struct CleanerRoot: View {
    @ObservedObject var state: CleanerState

    var body: some View {
        HStack(spacing: 0) {
            CleanerSidebar(selection: $state.module)
                .frame(width: 200)
            Divider()
            CleanerDetail(state: state)
                .id(state.module)          // a fresh page every time the selection changes
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.pageBackground)
        }
        .tint(Theme.dusk)
        .accentColor(Theme.dusk)
        .frame(minWidth: 720, minHeight: 480)
    }
}

/// Plain buttons rather than a selectable List: a click always switches the page, whatever
/// the page in front is doing (a List's selection could be swallowed by a page's own list).
struct CleanerSidebar: View {
    @Binding var selection: CleanerModule

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("swoop")
                    .font(Theme.wordmark(22))
                    .foregroundColor(Theme.dusk)
                    .padding(.horizontal, 12).padding(.top, 30).padding(.bottom, 6)
                ForEach(CleanerModule.sections, id: \.self) { section in
                    if !section.isEmpty {
                        Text(section.uppercased())
                            .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 3)
                    }
                    ForEach(CleanerModule.allCases.filter { $0.section == section }) { m in
                        SidebarRow(module: m, selected: selection == m) { selection = m }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .background(VisualEffectBackground(material: .sidebar))
    }
}

struct SidebarRow: View {
    let module: CleanerModule
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: module.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundColor(selected ? .white : Theme.dusk)
                Text(module.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundColor(selected ? .white : .primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.dusk : (hover ? Color.primary.opacity(0.06) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(module.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CleanerDetail: View {
    @ObservedObject var state: CleanerState

    var body: some View {
        switch state.module {
        case .smartScan: SmartScanView(state: state, m: state.smartScan)
        case .junk: JunkView(state: state, m: state.junk)
        case .spaceLens: SpaceLensView(m: state.spaceLens)
        case .largeFiles: LargeFilesView(state: state, m: state.largeFiles)
        case .duplicates: DuplicatesView(m: state.duplicates)
        case .uninstaller: UninstallerView(state: state, m: state.uninstaller)
        case .loginItems: LoginItemsView(m: state.loginItems)
        case .security: SecurityView(state: state, m: state.security)
        case .updates: UpdatesView(state: state, m: state.updates)
        case .maintenance: MaintenanceView()
        case .privacy: PrivacyView()
        case .cloud: CloudStorageView()
        case .battery: BatteryView()
        case .restore: RestoreView()
        }
    }
}

// MARK: - Shared pieces

/// Page title for a cleaner module.
struct ModuleHeader<Trailing: View>: View {
    let module: CleanerModule
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        PageHeader(title: module.title, subtitle: subtitle ?? module.subtitle) { trailing }
    }
}

extension ModuleHeader where Trailing == EmptyView {
    init(module: CleanerModule, subtitle: String? = nil) {
        self.module = module
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

/// Info button that shows the "why this is safe" note.
struct WhySafe: View {
    let note: String
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle").foregroundColor(.secondary) }
            .buttonStyle(.borderless)
            .help(note)
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Why this is safe").font(.headline)
                    Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14).frame(width: 300)
            }
    }
}

/// Round checkbox in the accent colour.
struct CheckCircle: View {
    @Binding var on: Bool
    var mixed = false
    var body: some View {
        Button { on.toggle() } label: {
            Image(systemName: on ? "checkmark.circle.fill" : (mixed ? "minus.circle.fill" : "circle"))
                .font(.system(size: 17))
                .foregroundColor(on || mixed ? Theme.dusk : Color.secondary.opacity(0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Selected" : "Not selected")
    }
}

/// CleanItems grouped into soft cards: each group shows its total and a tick; its items sit
/// behind "Show details" unless `expanded` is set.
struct CleanItemList: View {
    @Binding var items: [CleanItem]
    var emptyText = "Nothing found."
    var expanded = false
    @State private var open: Set<String> = []

    var groups: [String] {
        var seen: [String] = []
        for i in items where !seen.contains(i.group) { seen.append(i.group) }
        return seen
    }

    var body: some View {
        if items.isEmpty {
            EmptyStateView(symbol: "checkmark.circle", title: "All clear", message: emptyText)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(groups, id: \.self) { g in groupCard(g) }
                }
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18).padding(.top, 2)
            }
        }
    }

    @ViewBuilder private func groupCard(_ g: String) -> some View {
        let idx = items.indices.filter { items[$0].group == g }
        let total = idx.reduce(Int64(0)) { $0 + items[$1].size }
        let on = idx.filter { items[$0].selected }.count
        let isOpen = expanded || open.contains(g)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                CheckCircle(on: Binding(get: { on == idx.count }, set: { v in for i in idx { items[i].selected = v } }),
                            mixed: on > 0 && on < idx.count)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("\(idx.count) item\(idx.count == 1 ? "" : "s")\(on > 0 && on < idx.count ? " · \(on) selected" : "")")
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
                Spacer()
                Text(Bytes.format(total)).font(.system(size: 14, weight: .medium)).monospacedDigit()
                if !expanded {
                    DetailsToggle(shown: Binding(get: { open.contains(g) }, set: { v in if v { open.insert(g) } else { open.remove(g) } }))
                }
            }
            if isOpen {
                VStack(spacing: 0) {
                    ForEach(idx, id: \.self) { i in
                        Divider().padding(.leading, 30)
                        itemRow(i)
                    }
                }
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .card(padding: 14)
    }

    private func itemRow(_ i: Int) -> some View {
        HStack(spacing: 10) {
            CheckCircle(on: $items[i].selected)
            Image(nsImage: IconCache.icon(for: items[i].url.path)).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(items[i].url.lastPathComponent).font(.system(size: 12.5)).lineLimit(1)
                Text((items[i].url.path as NSString).abbreviatingWithTildeInPath + (items[i].detail.isEmpty ? "" : " · " + items[i].detail))
                    .font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(Bytes.format(items[i].size)).font(.system(size: 12)).monospacedDigit().foregroundColor(.secondary)
            WhySafe(note: items[i].note)
            Button { NSWorkspace.shared.activateFileViewerSelecting([items[i].url]) } label: {
                Image(systemName: "arrow.right.circle").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless).help("Show in Finder")
        }
        .padding(.vertical, 7)
    }
}

/// Where removed items go, in a few words.
var removalDestinationText: String {
    Prefs.shared.deletePermanently ? "Deleted permanently" : "Moves to the Trash · Undo any time"
}

/// Summary + primary button for a list of CleanItems.
struct CleanBar: View {
    let items: [CleanItem]
    let buttonTitle: String
    var busy = false
    let action: () -> Void

    var selected: [CleanItem] { items.filter { $0.selected } }

    var body: some View {
        StickyActionBar {
            BarSummary(title: selected.isEmpty ? "Nothing selected" : "\(selected.count) selected · \(Bytes.format(selected.reduce(Int64(0)) { $0 + $1.size }))",
                       detail: removalDestinationText)
        } actions: {
            Button(buttonTitle, action: action)
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || busy)
        }
    }
}

// Kept for pages that still use the older names.
struct ScanningView: View {
    let text: String
    var body: some View { ScanningStateView(title: "Scanning…", detail: text) }
}

struct StartView: View {
    var symbol = "sparkles"
    var title = ""
    let text: String
    let button: String
    let action: () -> Void
    var body: some View {
        EmptyStateView(symbol: symbol, title: title.isEmpty ? "Ready when you are" : title, message: text, button: button, action: action)
    }
}

// MARK: - Clean flow: confirm sheet → progress → done (with Undo)

/// Drives a removal for any page: confirmation, progress in small batches (so the window
/// stays responsive), then a done state whose Undo puts everything back from the Trash.
final class CleanFlow: ObservableObject {
    enum Phase: Equatable {
        case idle
        case removing(done: Int, total: Int)
        case done
    }

    struct Request {
        var title: String           // "Uninstall Figma?"
        var message: String
        var confirm: String         // "Uninstall"
        var urls: [URL]
        var permanentURLs: [URL] = []   // already in the Trash: erased
        var reasons: [URL: String] = [:]
        var module: String
        var defaultReason: String
        var bytes: Int64
        var doneTitle: (RemovalReport) -> String = { r in "Freed \(Bytes.format(r.bytes))" }
    }

    @Published var phase: Phase = .idle
    @Published var pending: Request?
    @Published private(set) var report = RemovalReport()
    @Published private(set) var doneTitle = ""
    @Published private(set) var undone = false
    var before: (() -> Bool)?
    var after: ((RemovalReport) -> Void)?

    var isBusy: Bool { if case .removing = phase { return true } else { return false } }

    func ask(_ r: Request) { pending = r }

    func confirmPending() {
        guard let r = pending else { return }
        pending = nil
        if let b = before, !b() { return }
        let all = r.urls.map { ($0, false) } + r.permanentURLs.map { ($0, true) }
        report = RemovalReport()
        undone = false
        phase = .removing(done: 0, total: all.count)
        step(all[...], request: r)
    }

    private func step(_ rest: ArraySlice<(URL, Bool)>, request r: Request) {
        guard !rest.isEmpty else {
            FileRemover.shared.summarizeFailuresOnly(report)
            doneTitle = r.doneTitle(report)
            phase = .done
            after?(report)
            return
        }
        let batch = Array(rest.prefix(20))
        DispatchQueue.main.async {
            let normal = batch.filter { !$0.1 }.map { $0.0 }
            let permanent = batch.filter { $0.1 }.map { $0.0 }
            if !normal.isEmpty {
                self.report.merge(FileRemover.shared.remove(normal, module: r.module, reasons: r.reasons, defaultReason: r.defaultReason))
            }
            if !permanent.isEmpty {
                self.report.merge(FileRemover.shared.remove(permanent, module: r.module, reasons: r.reasons,
                                                            defaultReason: SafetyNotes.note(forRule: "trash"), forcePermanent: true))
            }
            if case .removing(let d, let t) = self.phase { self.phase = .removing(done: d + batch.count, total: t) }
            self.step(rest.dropFirst(batch.count), request: r)
        }
    }

    var canUndo: Bool {
        !undone && FileRemover.shared.log.records.contains { report.recordIDs.contains($0.id) && $0.canRestore }
    }

    func undo() {
        let errors = FileRemover.shared.undo(report.recordIDs)
        undone = true
        if errors.isEmpty { Notifier.show("Put back \(report.removed) item\(report.removed == 1 ? "" : "s")") }
        else { Actions.info("Some items couldn't be put back", errors.prefix(8).joined(separator: "\n")) }
        after?(report)
    }

    func finish() { phase = .idle }

    var doneMessage: String {
        if undone { return "Everything was put back where it was." }
        var s = "\(report.removed) item\(report.removed == 1 ? "" : "s") "
        s += Prefs.shared.deletePermanently ? "deleted." : "moved to the Trash. Undo puts them back."
        if !report.failures.isEmpty { s += " \(report.failures.count) skipped." }
        return s
    }

    /// Builds a request from CleanItems (items already in the Trash are erased permanently).
    static func request(for items: [CleanItem], module: String, title: String, confirm: String) -> Request? {
        let sel = items.filter { $0.selected }
        guard !sel.isEmpty else { return nil }
        let trashTitle = JunkCategory.trash.title
        let bytes = sel.reduce(Int64(0)) { $0 + $1.size }
        var msg = Prefs.shared.deletePermanently
            ? "\(Bytes.format(bytes)) will be deleted permanently."
            : "\(Bytes.format(bytes)) will be moved to the Trash. You can undo this."
        if sel.contains(where: { $0.group == trashTitle }) { msg += " Items already in the Trash are erased for good." }
        return Request(title: title, message: msg, confirm: confirm,
                       urls: sel.filter { $0.group != trashTitle }.map { $0.url },
                       permanentURLs: sel.filter { $0.group == trashTitle }.map { $0.url },
                       reasons: Dictionary(sel.map { ($0.url, $0.note) }, uniquingKeysWith: { a, _ in a }),
                       module: module, defaultReason: module, bytes: bytes)
    }
}

/// Confirmation sheet for a CleanFlow request.
struct ConfirmRemovalSheet: View {
    @ObservedObject var flow: CleanFlow

    var body: some View {
        if let r = flow.pending {
            VStack(spacing: 14) {
                Image(systemName: Prefs.shared.deletePermanently ? "trash.slash" : "trash")
                    .font(.system(size: 26)).foregroundColor(Theme.dusk)
                    .frame(width: 60, height: 60).background(Circle().fill(Theme.dusk.opacity(0.1)))
                Text(r.title).font(.system(size: 17, weight: .bold)).multilineTextAlignment(.center)
                Text(r.message).font(.system(size: 13)).foregroundColor(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Cancel") { flow.pending = nil }.buttonStyle(SecondaryButtonStyle(large: true)).keyboardShortcut(.cancelAction)
                    Button(r.confirm) { flow.confirmPending() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                }
                .padding(.top, 4)
            }
            .padding(28)
            .frame(width: 380)
        }
    }
}

extension View {
    /// Shows the flow's confirmation sheet.
    func cleanFlowSheet(_ flow: CleanFlow) -> some View {
        sheet(isPresented: Binding(get: { flow.pending != nil }, set: { if !$0 { flow.pending = nil } })) {
            ConfirmRemovalSheet(flow: flow)
        }
    }
}

/// Wraps a page's results: progress while removing, the done state after.
struct CleanFlowContainer<Content: View>: View {
    @ObservedObject var flow: CleanFlow
    @ViewBuilder var content: Content

    var body: some View {
        switch flow.phase {
        case .idle: content
        case .removing(let d, let t):
            ScanningStateView(title: "Removing…", detail: "\(d) of \(t)", progress: t > 0 ? Double(d) / Double(t) : nil)
        case .done:
            DoneStateView(title: flow.undone ? "Put back" : flow.doneTitle, message: flow.doneMessage,
                          canUndo: flow.canUndo, undo: flow.undo, done: flow.finish)
        }
    }
}

/// Removes CleanItems, permanently for things already in the Trash (used by automatic flows).
enum CleanRunner {
    static func clean(_ items: [CleanItem], module: String) -> RemovalReport? {
        let sel = items.filter { $0.selected }
        guard !sel.isEmpty else { return nil }
        let total = sel.reduce(Int64(0)) { $0 + $1.size }
        let trashItems = sel.filter { $0.group == JunkCategory.trash.title }
        let others = sel.filter { $0.group != JunkCategory.trash.title }
        let permanent = Prefs.shared.deletePermanently
        var msg = permanent ? "\(Bytes.format(total)) will be deleted permanently."
                            : "\(Bytes.format(total)) will be moved to the Trash. Undo any time in Restore."
        if !trashItems.isEmpty { msg += "\n\nItems already in the Trash are erased permanently." }
        guard Actions.confirm("Clean \(sel.count) item\(sel.count == 1 ? "" : "s")?", msg,
                              ok: permanent ? "Delete" : "Clean", destructive: permanent || !trashItems.isEmpty) else { return nil }
        let reasons = Dictionary(sel.map { ($0.url, $0.note) }, uniquingKeysWith: { a, _ in a })
        var r = FileRemover.shared.remove(others.map { $0.url }, module: module, reasons: reasons, defaultReason: module)
        if !trashItems.isEmpty {
            let t = FileRemover.shared.remove(trashItems.map { $0.url }, module: module, reasons: reasons,
                                              defaultReason: SafetyNotes.note(forRule: "trash"), forcePermanent: true)
            r.merge(t)
        }
        FileRemover.shared.summarize(r)
        return r
    }
}
