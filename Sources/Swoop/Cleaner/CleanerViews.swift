// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import SwoopCore

// MARK: - Smart Scan

final class SmartScanModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case junk, leftovers, security, large, updates
        var title: String {
            switch self {
            case .junk: return "System junk"
            case .leftovers: return "Leftovers of deleted apps"
            case .security: return "Security"
            case .large: return "Large files"
            case .updates: return "App updates"
            }
        }
    }

    @Published var running = false
    @Published var done = false
    @Published var step: Step = .junk
    @Published var status = ""
    @Published var items: [CleanItem] = []
    @Published var suspicious = 0
    @Published var review = 0
    @Published var updates: Int?
    @Published var largeCount = 0
    @Published var largeBytes: Int64 = 0
    @Published var showDetails = false
    let flow = CleanFlow()

    init() { flow.after = { [weak self] _ in self?.items.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) } } }

    var selectedBytes: Int64 { items.filter { $0.selected }.reduce(0) { $0 + $1.size } }

    func start() {
        guard !running else { return }
        running = true; done = false; items = []; step = .junk
        DispatchQueue.global(qos: .userInitiated).async {
            let junk = JunkScanner.scan(rules: JunkScanner.enabledRules) { t in DispatchQueue.main.async { self.status = t } }
            DispatchQueue.main.async { self.step = .leftovers; self.status = "" }
            let orphans = Uninstaller.orphans().map { i in
                CleanItem(url: i.url, size: i.size, group: "Leftovers of deleted apps", note: i.note, selected: false, detail: i.detail)
            }
            DispatchQueue.main.async { self.step = .security }
            let sec = SecurityScanner.scan()
            DispatchQueue.main.async { self.step = .large }
            let large = LargeFileScanner.scan(root: FileManager.default.homeDirectoryForCurrentUser, minBytes: 1_000_000_000)
            DispatchQueue.main.async {
                self.items = junk + orphans
                self.suspicious = sec.launch.filter { $0.finding.severity == .suspicious }.count
                    + sec.extensions.filter { $0.finding.severity == .suspicious }.count
                self.review = sec.launch.filter { $0.finding.severity == .review }.count
                self.largeCount = large.count
                self.largeBytes = large.reduce(0) { $0 + $1.size }
                self.step = .updates
                UpdateChecker.check(progress: { _, _ in }) { rows in
                    self.updates = rows.filter { $0.hasUpdate }.count
                    self.running = false
                    self.done = true
                }
            }
        }
    }

    func clean() {
        guard let r = CleanFlow.request(for: items, module: "Smart Scan", title: "Clean \(Bytes.format(selectedBytes))?", confirm: "Clean") else { return }
        flow.ask(r)
    }
}

struct SmartScanView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: SmartScanModel
    @ObservedObject private var flow: CleanFlow

    init(state: CleanerState, m: SmartScanModel) {
        self.state = state
        self.m = m
        self._flow = ObservedObject(wrappedValue: m.flow)
    }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .smartScan) {
                if m.done && !m.running && flow.phase == .idle { Button("Scan Again") { m.start() }.buttonStyle(.secondary) }
            }
            CleanFlowContainer(flow: flow) {
                if m.running {
                    progress
                } else if !m.done {
                    EmptyStateView(symbol: "sparkles", title: "Scan your Mac",
                                   message: "Finds junk, leftovers, threats, big files and updates. Nothing is removed until you say so.",
                                   button: "Start Scan", action: m.start)
                } else {
                    results
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.done && !m.running && flow.phase == .idle {
                CleanBar(items: m.items, buttonTitle: m.selectedBytes > 0 ? "Clean \(Bytes.format(m.selectedBytes))" : "Clean", busy: flow.isBusy) { m.clean() }
            }
        }
        .cleanFlowSheet(flow)
        .onAppear { if state.consumeAutoStart(.smartScan) { m.start() } }
        .onChange(of: state.autoStartToken) { _ in if state.consumeAutoStart(.smartScan) { m.start() } }
    }

    private var progress: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            ProgressView().controlSize(.large)
            Text("Scanning…").font(.system(size: 20, weight: .semibold))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(SmartScanModel.Step.allCases, id: \.rawValue) { s in
                    HStack(spacing: 10) {
                        Image(systemName: s.rawValue < m.step.rawValue ? "checkmark.circle.fill" : (s == m.step ? "circle.dotted" : "circle"))
                            .foregroundColor(s.rawValue <= m.step.rawValue ? Theme.dusk : .secondary.opacity(0.5))
                        Text(s.title).font(.system(size: 13, weight: s == m.step ? .semibold : .regular))
                            .foregroundColor(s.rawValue <= m.step.rawValue ? .primary : .secondary)
                    }
                }
            }
            .frame(width: 240, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.selectedBytes > 0 ? "\(Bytes.format(m.selectedBytes)) ready to clean" : "Your Mac looks tidy")
                        .font(.system(size: 30, weight: .bold)).monospacedDigit()
                    Text(m.suspicious > 0 ? "\(m.suspicious) suspicious item\(m.suspicious == 1 ? "" : "s") need a look." : "No threats found.")
                        .font(.system(size: 13)).foregroundColor(.secondary)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    SummaryCard(title: "Junk", value: Bytes.format(m.selectedBytes), symbol: "trash") { state.module = .junk }
                    SummaryCard(title: "Security", value: m.suspicious > 0 ? "\(m.suspicious) suspicious" : (m.review > 0 ? "\(m.review) to review" : "No threats"),
                                symbol: "checkmark.shield", tint: m.suspicious > 0 ? .red : Theme.dusk) { state.module = .security }
                    SummaryCard(title: "Large files", value: m.largeCount == 0 ? "None over 1 GB" : "\(m.largeCount) · \(Bytes.format(m.largeBytes))",
                                symbol: "doc.zipper") { state.module = .largeFiles }
                    SummaryCard(title: "App updates", value: m.updates.map { $0 == 0 ? "All up to date" : "\($0) available" } ?? "Checking…",
                                symbol: "arrow.down.app") { state.module = .updates }
                }
                if !m.items.isEmpty {
                    Text("What will be cleaned").font(.system(size: 15, weight: .semibold)).padding(.top, 4)
                    CleanItemCards(items: $m.items)
                }
            }
            .padding(.horizontal, Theme.pagePadding).padding(.bottom, 20)
        }
    }
}

/// The group cards of CleanItemList without their own scroll view (for pages that scroll).
struct CleanItemCards: View {
    @Binding var items: [CleanItem]
    var body: some View {
        CleanItemListBody(items: $items)
    }
}

struct CleanItemListBody: View {
    @Binding var items: [CleanItem]
    var expanded = false
    /// One card with every item as a row, its group as the caption (Uninstaller).
    var flat = false
    @State private var open: Set<String> = []

    var body: some View {
        if flat { flatBody } else { groupedBody }
    }

    private var flatBody: some View {
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                if i > 0 { Divider().padding(.leading, 58) }
                CleanItemRow(item: $items[i], caption: items[i].group == "Application" ? "The app" : items[i].group, large: true)
            }
        }
        .card(padding: 10)
    }

    @ViewBuilder private var groupedBody: some View {
        let groups: [String] = items.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } }
        VStack(spacing: 10) {
            ForEach(groups, id: \.self) { g in
                let idx = items.indices.filter { items[$0].group == g }
                let total = idx.reduce(Int64(0)) { $0 + items[$1].size }
                let on = idx.filter { items[$0].selected }.count
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        CheckCircle(on: Binding(get: { on == idx.count }, set: { v in for i in idx { items[i].selected = v } }),
                                    mixed: on > 0 && on < idx.count)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text("\(idx.count) item\(idx.count == 1 ? "" : "s")").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(Bytes.format(total)).font(.system(size: 14, weight: .medium)).monospacedDigit()
                        if !expanded {
                            DetailsToggle(shown: Binding(get: { open.contains(g) }, set: { v in if v { open.insert(g) } else { open.remove(g) } }))
                        }
                    }
                    if expanded || open.contains(g) {
                        VStack(spacing: 0) {
                            ForEach(idx, id: \.self) { i in
                                Divider().padding(.leading, 30)
                                CleanItemRow(item: $items[i])
                            }
                        }.padding(.top, 8)
                    }
                }
                .card(padding: 14)
            }
        }
    }
}

struct CleanItemRow: View {
    @Binding var item: CleanItem
    /// Shown instead of the path (the path stays in the tooltip).
    var caption: String?
    var large = false
    var body: some View {
        HStack(spacing: 10) {
            CheckCircle(on: $item.selected)
            Image(nsImage: IconCache.icon(for: item.url.path)).resizable().frame(width: large ? 24 : 18, height: large ? 24 : 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.url.lastPathComponent).font(.system(size: large ? 13 : 12.5)).lineLimit(1).truncationMode(.middle)
                Text(caption ?? ((item.url.path as NSString).abbreviatingWithTildeInPath + (item.detail.isEmpty ? "" : " · " + item.detail)))
                    .font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help((item.url.path as NSString).abbreviatingWithTildeInPath)
            Spacer(minLength: 8)
            Text(Bytes.format(item.size)).font(.system(size: 12)).monospacedDigit().foregroundColor(.secondary)
            WhySafe(note: item.note)
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                Image(systemName: "arrow.right.circle").foregroundColor(.secondary)
            }
            .buttonStyle(.borderless).help("Show in Finder")
        }
        .padding(.vertical, 7)
    }
}

struct SummaryCard: View {
    let title: String
    let value: String
    let symbol: String
    var tint: Color = Theme.dusk
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SymbolTile(symbol: symbol, tint: tint, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 11)).foregroundColor(.secondary)
                    Text(value).font(.system(size: 15, weight: .semibold)).lineLimit(1).monospacedDigit()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary.opacity(hover ? 1 : 0.5))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - System Junk

final class JunkModel: ObservableObject {
    @Published var items: [CleanItem] = []
    @Published var scanning = false
    @Published var scanned = false
    @Published var status = ""
    let flow = CleanFlow()

    init() { flow.after = { [weak self] _ in self?.items.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) } } }

    func scan() {
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = JunkScanner.scan(rules: JunkScanner.enabledRules) { t in DispatchQueue.main.async { self.status = t } }
            DispatchQueue.main.async { self.items = found; self.scanning = false; self.scanned = true }
        }
    }

    func clean() {
        let b = items.filter { $0.selected }.reduce(Int64(0)) { $0 + $1.size }
        if let r = CleanFlow.request(for: items, module: "System Junk", title: "Clean \(Bytes.format(b)) of junk?", confirm: "Clean") { flow.ask(r) }
    }
}

struct JunkView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: JunkModel
    @ObservedObject private var flow: CleanFlow
    @ObservedObject private var prefs = Prefs.shared

    init(state: CleanerState, m: JunkModel) { self.state = state; self.m = m; self._flow = ObservedObject(wrappedValue: m.flow) }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .junk) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(JunkRules.all) { r in
                            Toggle(r.title, isOn: Binding(get: { prefs.enabledJunkRules.contains(r.id) }, set: { on in
                                if on { prefs.enabledJunkRules.append(r.id) } else { prefs.enabledJunkRules.removeAll { $0 == r.id } }
                            }))
                        }
                    } label: { Label("Categories", systemImage: "slider.horizontal.3") }
                    .menuStyle(.borderlessButton).fixedSize()
                    if m.scanned && flow.phase == .idle { Button("Rescan") { m.scan() }.buttonStyle(.secondary) }
                }
            }
            CleanFlowContainer(flow: flow) {
                if m.scanning { ScanningStateView(title: "Looking for junk…", detail: m.status) }
                else if !m.scanned {
                    EmptyStateView(symbol: "trash", title: "Find system junk",
                                   message: "Checks \(JunkScanner.enabledRules.count) places. You review everything first.",
                                   button: "Scan", action: m.scan)
                } else {
                    CleanItemList(items: $m.items, emptyText: "No junk found. Your Mac is clean.")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.scanned && !m.scanning && flow.phase == .idle && !m.items.isEmpty {
                CleanBar(items: m.items, buttonTitle: "Clean", busy: flow.isBusy) { m.clean() }
            }
        }
        .cleanFlowSheet(flow)
        .onAppear { if state.consumeAutoStart(.junk) { m.scan() } }
        .onChange(of: state.autoStartToken) { _ in if state.consumeAutoStart(.junk) { m.scan() } }
    }
}

// MARK: - Large & Old Files

final class LargeFilesModel: ObservableObject {
    @Published var all: [FoundFile] = []
    @Published var selected = Set<String>()
    @Published var scanning = false
    @Published var scanned = false
    @Published var count = 0
    @Published var filter = LargeFileFilter(minBytes: 100_000_000, olderThanDays: 0, kind: .all)
    let flow = CleanFlow()
    private var cancel = CancelToken()

    init() {
        flow.after = { [weak self] _ in
            guard let self = self else { return }
            self.all.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
            self.selected = self.selected.filter { FileManager.default.fileExists(atPath: $0) }
        }
    }

    var visible: [FoundFile] { all.filter { filter.matches(path: $0.path, size: $0.size, lastUsed: $0.lastUsed) } }
    var selectedFiles: [FoundFile] { visible.filter { selected.contains($0.path) } }

    func scan() {
        cancel.cancel(); cancel = CancelToken()
        let c = cancel
        scanning = true; selected = []
        DispatchQueue.global(qos: .userInitiated).async {
            let found = LargeFileScanner.scan(root: FileManager.default.homeDirectoryForCurrentUser, minBytes: 20_000_000, cancel: c) { n in
                DispatchQueue.main.async { self.count = n }
            }
            DispatchQueue.main.async { self.all = found; self.scanning = false; self.scanned = true }
        }
    }

    func remove() {
        let sel = selectedFiles
        guard !sel.isEmpty else { return }
        let bytes = sel.reduce(Int64(0)) { $0 + $1.size }
        flow.ask(.init(title: "Move \(sel.count) file\(sel.count == 1 ? "" : "s") to the Trash?",
                       message: Prefs.shared.deletePermanently ? "\(Bytes.format(bytes)) will be deleted permanently." : "\(Bytes.format(bytes)) will be moved to the Trash. You can undo this.",
                       confirm: Prefs.shared.deletePermanently ? "Delete" : "Move to Trash",
                       urls: sel.map { URL(fileURLWithPath: $0.path) }, module: "Large & Old Files",
                       defaultReason: SafetyNotes.largeFile, bytes: bytes))
    }
}

struct LargeFilesView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: LargeFilesModel
    @ObservedObject private var flow: CleanFlow
    let sizes: [(String, Int64)] = [("20 MB", 20_000_000), ("100 MB", 100_000_000), ("500 MB", 500_000_000), ("1 GB", 1_000_000_000), ("5 GB", 5_000_000_000)]
    let ages: [(String, Int)] = [("Any age", 0), ("Unused 1 month", 30), ("Unused 6 months", 182), ("Unused 1 year", 365), ("Unused 2 years", 730)]

    init(state: CleanerState, m: LargeFilesModel) { self.state = state; self.m = m; self._flow = ObservedObject(wrappedValue: m.flow) }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .largeFiles) {
                if m.scanned && flow.phase == .idle { Button("Rescan") { m.scan() }.buttonStyle(.secondary) }
            }
            CleanFlowContainer(flow: flow) {
                if m.scanning { ScanningStateView(title: "Looking for large files…", detail: "\(m.count) files checked") }
                else if !m.scanned {
                    EmptyStateView(symbol: "doc.zipper", title: "Find large files",
                                   message: "Looks through your home folder. Nothing is selected for you.", button: "Scan", action: m.scan)
                } else {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            filterMenu(sizes.first { $0.1 == m.filter.minBytes }.map { "Over " + $0.0 } ?? "Size") {
                                ForEach(sizes.indices, id: \.self) { i in Button("Over " + sizes[i].0) { m.filter.minBytes = sizes[i].1 } }
                            }
                            filterMenu(ages.first { $0.1 == m.filter.olderThanDays }?.0 ?? "Age") {
                                ForEach(ages.indices, id: \.self) { i in Button(ages[i].0) { m.filter.olderThanDays = ages[i].1 } }
                            }
                            filterMenu(m.filter.kind.title) {
                                ForEach(FileKind.allCases) { k in Button(k.title) { m.filter.kind = k } }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Theme.pagePadding)
                        if m.visible.isEmpty {
                            EmptyStateView(symbol: "checkmark.circle", title: "Nothing this big", message: "Try a smaller size or any age.")
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(m.visible.enumerated()), id: \.element.id) { i, f in
                                        if i > 0 { Divider().padding(.leading, 44) }
                                        fileRow(f)
                                    }
                                }
                                .card(padding: 10)
                                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.scanned && !m.scanning && flow.phase == .idle {
                let sel = m.selectedFiles
                StickyActionBar {
                    BarSummary(title: sel.isEmpty ? "\(m.visible.count) files · select the ones to remove" : "\(sel.count) selected · \(Bytes.format(sel.reduce(0) { $0 + $1.size }))",
                               detail: removalDestinationText)
                } actions: {
                    Button(sel.isEmpty ? "Move to Trash" : "Move \(sel.count) to Trash") { m.remove() }
                        .buttonStyle(.primary).disabled(sel.isEmpty).keyboardShortcut(.defaultAction)
                }
            }
        }
        .cleanFlowSheet(flow)
        .onAppear { if state.consumeAutoStart(.largeFiles) { m.scan() } }
        .onChange(of: state.autoStartToken) { _ in if state.consumeAutoStart(.largeFiles) { m.scan() } }
    }

    private func filterMenu<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        Menu { content() } label: { Text(title).font(.system(size: 12, weight: .medium)) }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private func fileRow(_ f: FoundFile) -> some View {
        HStack(spacing: 10) {
            CheckCircle(on: Binding(get: { m.selected.contains(f.path) }, set: { v in if v { m.selected.insert(f.path) } else { m.selected.remove(f.path) } }))
            Image(nsImage: IconCache.icon(for: f.path)).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text((f.path as NSString).lastPathComponent).font(.system(size: 12.5)).lineLimit(1)
                Text((f.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let d = f.lastUsed { Text(d, style: .date).font(.system(size: 11)).foregroundColor(.secondary) }
            Text(Bytes.format(f.size)).font(.system(size: 12.5, weight: .medium)).monospacedDigit().frame(width: 72, alignment: .trailing)
            Button { Actions.quickLook(URL(fileURLWithPath: f.path)) } label: { Image(systemName: "eye").foregroundColor(.secondary) }.buttonStyle(.borderless)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } label: { Image(systemName: "arrow.right.circle").foregroundColor(.secondary) }.buttonStyle(.borderless)
        }
        .padding(.vertical, 6).padding(.horizontal, 4)
    }
}

// MARK: - Duplicates

final class DuplicatesModel: ObservableObject {
    @Published var folders: [URL] = ["Downloads", "Documents", "Desktop"].map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0) }
    @Published var groups: [[FoundFile]] = []
    @Published var selected = Set<String>()
    @Published var scanning = false
    @Published var scanned = false
    @Published var status = ""
    let flow = CleanFlow()

    init() { flow.after = { [weak self] _ in self?.prune() } }

    func scan() {
        scanning = true
        let f = folders
        DispatchQueue.global(qos: .userInitiated).async {
            let g = DuplicateScanner.scan(folders: f) { s in DispatchQueue.main.async { self.status = s } }
            DispatchQueue.main.async {
                self.groups = g
                // Keep the oldest copy of each group; select the rest.
                self.selected = Set(g.flatMap { $0.dropFirst().map { $0.path } })
                self.scanning = false
                self.scanned = true
            }
        }
    }

    private func prune() {
        let fm = FileManager.default
        groups = groups.map { $0.filter { fm.fileExists(atPath: $0.path) } }.filter { $0.count > 1 }
        selected = selected.filter { fm.fileExists(atPath: $0) }
    }

    /// Never every copy of a group.
    var safeSelection: [FoundFile] {
        groups.flatMap { g -> [FoundFile] in
            let chosen = g.filter { selected.contains($0.path) }
            return chosen.count == g.count ? Array(chosen.dropFirst()) : chosen
        }
    }

    func remove() {
        let s = safeSelection
        guard !s.isEmpty else { return }
        let bytes = s.reduce(Int64(0)) { $0 + $1.size }
        flow.ask(.init(title: "Remove \(s.count) duplicate\(s.count == 1 ? "" : "s")?",
                       message: "\(Bytes.format(bytes)) freed. One copy of every file is always kept. You can undo this.",
                       confirm: "Remove", urls: s.map { URL(fileURLWithPath: $0.path) }, module: "Duplicates",
                       defaultReason: SafetyNotes.duplicate, bytes: bytes))
    }
}

struct DuplicatesView: View {
    @ObservedObject var m: DuplicatesModel
    @ObservedObject private var flow: CleanFlow

    init(m: DuplicatesModel) { self.m = m; self._flow = ObservedObject(wrappedValue: m.flow) }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .duplicates) {
                HStack(spacing: 8) {
                    Button("Add Folder…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
                        if p.runModal() == .OK { m.folders += p.urls }
                    }.buttonStyle(.secondary)
                    if m.scanned && flow.phase == .idle { Button("Rescan") { m.scan() }.buttonStyle(.secondary) }
                }
            }
            CleanFlowContainer(flow: flow) {
                if m.scanning { ScanningStateView(title: "Comparing files…", detail: m.status) }
                else if !m.scanned {
                    EmptyStateView(symbol: "doc.on.doc", title: "Find duplicates",
                                   message: "Byte-for-byte copies in " + m.folders.map { $0.lastPathComponent }.joined(separator: ", ") + ".",
                                   button: "Scan", action: m.scan)
                } else if m.groups.isEmpty {
                    EmptyStateView(symbol: "checkmark.circle", title: "No duplicates", message: "Every file here is one of a kind.", button: "Scan Again", action: m.scan)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(m.groups.enumerated()), id: \.offset) { _, g in groupCard(g) }
                        }
                        .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.scanned && !m.scanning && flow.phase == .idle && !m.groups.isEmpty {
                let s = m.safeSelection
                StickyActionBar {
                    BarSummary(title: "\(s.count) duplicate\(s.count == 1 ? "" : "s") · \(Bytes.format(s.reduce(0) { $0 + $1.size }))",
                               detail: "The oldest copy is kept · " + removalDestinationText)
                } actions: {
                    Button("Remove \(s.count) Duplicate\(s.count == 1 ? "" : "s")") { m.remove() }
                        .buttonStyle(.primary).disabled(s.isEmpty).keyboardShortcut(.defaultAction)
                }
            }
        }
        .cleanFlowSheet(flow)
    }

    private func groupCard(_ g: [FoundFile]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text((g.first?.path as NSString?)?.lastPathComponent ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                Text("\(g.count) copies · \(Bytes.format(g.first?.size ?? 0)) each").font(.system(size: 11)).foregroundColor(.secondary)
            }
            ForEach(g) { f in
                HStack(spacing: 10) {
                    CheckCircle(on: Binding(get: { m.selected.contains(f.path) }, set: { v in if v { m.selected.insert(f.path) } else { m.selected.remove(f.path) } }))
                    Text((f.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if f.id == g.first?.id { Text("Kept").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.dusk) }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } label: { Image(systemName: "arrow.right.circle").foregroundColor(.secondary) }.buttonStyle(.borderless)
                }
            }
        }
        .card(padding: 14)
    }
}

// MARK: - Uninstaller

final class UninstallerModel: ObservableObject {
    @Published var apps: [InstalledApp] = []
    @Published var search = ""
    @Published var selectedPath: String?
    @Published var target: UninstallTarget?
    @Published var loading = false
    @Published var tab = 0
    @Published var orphans: [CleanItem] = []
    @Published var orphansScanned = false
    @Published var sizes: [String: Int64] = [:]
    /// Optional icon override (screenshots); otherwise the app's own icon.
    var iconOverride: NSImage?
    let flow = CleanFlow()
    let orphanFlow = CleanFlow()
    var loaded = false

    init() {
        flow.after = { [weak self] _ in self?.afterUninstall() }
        orphanFlow.after = { [weak self] _ in self?.orphans.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) } }
    }

    func loadIfNeeded() { if !loaded { load() } }

    func load() {
        loaded = true
        apps = Uninstaller.candidates()
        let list = apps
        DispatchQueue.global(qos: .utility).async {
            for a in list {
                let s = Sizer.size(of: URL(fileURLWithPath: a.path))
                DispatchQueue.main.async { self.sizes[a.path] = s }
            }
        }
    }

    func select(_ path: String) {
        guard flow.phase == .idle || flow.phase == .done else { return }
        if flow.phase == .done { flow.finish() }
        guard let app = apps.first(where: { $0.path == path }) ?? Providers.shared.installedApps.first(where: { $0.path == path }) else { return }
        if PaxGuardrails.isPaxApp(path: app.path, bundleID: app.bundleID) {
            Actions.info("Pax is protected", PaxProtection.note)
            return
        }
        selectedPath = path
        loading = true
        target = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let t = Uninstaller.leftovers(for: app)
            DispatchQueue.main.async {
                guard self.selectedPath == path else { return }
                // Never offer anything of Pax's, whatever matched.
                var safe = t
                safe.items.removeAll { PaxProtection.isProtectedPath($0.url.path) }
                self.target = safe
                self.loading = false
            }
        }
    }

    func scanOrphans() {
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let o = Uninstaller.orphans()
            DispatchQueue.main.async { self.orphans = o; self.orphansScanned = true; self.loading = false }
        }
    }

    var selectedItems: [CleanItem] { target?.items.filter { $0.selected } ?? [] }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var leftoverCount: Int { (target?.items.filter { $0.group != "Application" }.count) ?? 0 }

    func askUninstall() {
        guard let t = target, !PaxGuardrails.isPaxApp(path: t.app.path, bundleID: t.app.bundleID) else { return }
        let sel = t.items.filter { $0.selected }
        guard !sel.isEmpty else { return }
        let includesApp = sel.contains { $0.group == "Application" }
        let leftovers = sel.count - (includesApp ? 1 : 0)
        let title = includesApp ? "Uninstall \(t.app.name)?" : "Remove \(leftovers) leftover\(leftovers == 1 ? "" : "s") of \(t.app.name)?"
        var what = includesApp ? "\(t.app.name)" : ""
        if leftovers > 0 { what += (what.isEmpty ? "" : " and ") + "\(leftovers) leftover\(leftovers == 1 ? "" : "s")" }
        let msg = Prefs.shared.deletePermanently
            ? "\(what) (\(Bytes.format(selectedBytes))) will be deleted permanently."
            : "\(what) (\(Bytes.format(selectedBytes))) will be moved to the Trash. You can undo this."
        let name = t.app.name
        flow.ask(.init(title: title, message: msg, confirm: includesApp ? "Uninstall" : "Remove",
                       urls: sel.map { $0.url }, reasons: Dictionary(sel.map { ($0.url, $0.note) }, uniquingKeysWith: { a, _ in a }),
                       module: "Uninstaller", defaultReason: "Uninstaller", bytes: selectedBytes,
                       doneTitle: { r in r.removed > 0 && includesApp ? "\(name) is uninstalled" : "Freed \(Bytes.format(r.bytes))" }))
        flow.before = { [weak self] in self?.prepare(t) ?? false }
    }

    /// Quits the app and stops its launch agents so nothing respawns.
    private func prepare(_ t: UninstallTarget) -> Bool {
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == t.app.path }) {
            guard Actions.confirm("Quit \(t.app.name)?", "It has to be closed before it can be removed.", ok: "Quit") else { return false }
            running.terminate()
            Thread.sleep(forTimeInterval: 1.5)
            if !running.isTerminated { running.forceTerminate() }
        }
        for i in t.items where i.selected && i.url.path.contains("/LaunchAgents/") {
            if let label = (NSDictionary(contentsOf: i.url)?["Label"] as? String), !PaxProtection.isPaxLaunchdLabel(label) {
                Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
            }
        }
        return true
    }

    private func afterUninstall() {
        if var t = target {
            t.items.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
            target = t.items.isEmpty ? nil : t
            if target == nil { selectedPath = nil }
        }
        Providers.shared.refreshApps(force: true)
        load()
    }

    func askRemoveOrphans() {
        let n = orphans.filter { $0.selected }.count
        if let r = CleanFlow.request(for: orphans, module: "Uninstaller (leftovers)",
                                     title: "Remove \(n) leftover\(n == 1 ? "" : "s")?", confirm: "Remove") { orphanFlow.ask(r) }
    }
}

struct UninstallerView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: UninstallerModel
    @ObservedObject private var flow: CleanFlow
    @ObservedObject private var orphanFlow: CleanFlow

    init(state: CleanerState, m: UninstallerModel) {
        self.state = state; self.m = m; self._flow = ObservedObject(wrappedValue: m.flow); self._orphanFlow = ObservedObject(wrappedValue: m.orphanFlow)
    }

    var filtered: [InstalledApp] {
        m.search.isEmpty ? m.apps : m.apps.filter { FuzzyMatcher.match(m.search, in: $0.name) != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .uninstaller) {
                Picker("", selection: $m.tab) { Text("Apps").tag(0); Text("Leftovers").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 180)
            }
            if m.tab == 0 { appsTab } else { leftoversTab }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
        .cleanFlowSheet(flow)
        .background(Color.clear.cleanFlowSheet(orphanFlow))
        .onAppear {
            m.loadIfNeeded()
            if let p = state.pendingAppPath { state.pendingAppPath = nil; m.tab = 0; m.select(p) }
        }
        .onChange(of: state.pendingAppPath) { p in if let p = p { state.pendingAppPath = nil; m.tab = 0; m.select(p) } }
    }

    // MARK: Apps

    private var appsTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("Search apps", text: $m.search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered, id: \.path) { a in appRow(a) }
                    }
                }
            }
            .padding(.leading, Theme.pagePadding).padding(.trailing, 12).padding(.bottom, 12)
            .frame(width: 270)
            Divider()
            Group {
                CleanFlowContainer(flow: flow) {
                    if m.loading { ScanningStateView(title: "Finding everything it left behind…") }
                    else if let t = m.target { targetDetail(t) }
                    else {
                        EmptyStateView(symbol: "xmark.app", title: "Choose an app",
                                       message: "You'll see the app and everything it left behind, ready to remove.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func appRow(_ a: InstalledApp) -> some View {
        let selected = m.selectedPath == a.path
        return Button { m.select(a.path) } label: {
            HStack(spacing: 10) {
                Image(nsImage: m.iconOverride ?? IconCache.icon(for: a.path)).resizable().frame(width: 24, height: 24)
                Text(a.name).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                    .foregroundColor(selected ? .white : .primary)
                Spacer(minLength: 4)
                if let s = m.sizes[a.path] {
                    Text(Bytes.format(s)).font(.system(size: 11)).monospacedDigit()
                        .foregroundColor(selected ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 8).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.dusk : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func targetDetail(_ t: UninstallTarget) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(nsImage: m.iconOverride ?? IconCache.icon(for: t.app.path)).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.app.name).font(.system(size: 20, weight: .bold)).lineLimit(1)
                        Text("\(Bytes.format(t.items.reduce(0) { $0 + $1.size })) in total · \(m.leftoverCount) leftover\(m.leftoverCount == 1 ? "" : "s")")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    Spacer()
                }
                CleanItemListBody(items: Binding(get: { m.target?.items ?? [] }, set: { m.target?.items = $0 }), expanded: true, flat: true)
                Text("Everything ticked is removed together. Items matched only by name are left unticked so you can check them.")
                    .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22).padding(.vertical, 6).padding(.bottom, 12)
        }
    }

    // MARK: Leftovers of deleted apps

    private var leftoversTab: some View {
        CleanFlowContainer(flow: orphanFlow) {
            if m.loading { ScanningStateView(title: "Checking your Library against installed apps…") }
            else if !m.orphansScanned {
                EmptyStateView(symbol: "tray", title: "Leftovers of deleted apps",
                               message: "Settings and caches from apps that are no longer installed.", button: "Find Leftovers", action: m.scanOrphans)
            } else {
                CleanItemList(items: $m.orphans, emptyText: "No leftovers from deleted apps.")
            }
        }
    }

    // MARK: Sticky bar

    @ViewBuilder private var bar: some View {
        if m.tab == 0, flow.phase == .idle, let t = m.target, !m.loading {
            let sel = m.selectedItems
            let includesApp = sel.contains { $0.group == "Application" }
            let leftovers = sel.count - (includesApp ? 1 : 0)
            StickyActionBar {
                BarSummary(title: sel.isEmpty ? "Nothing selected" : "\(sel.count) item\(sel.count == 1 ? "" : "s") · \(Bytes.format(m.selectedBytes))",
                           detail: removalDestinationText)
            } actions: {
                Button(includesApp || sel.isEmpty ? "Uninstall \(t.app.name)" : "Remove \(leftovers) Leftover\(leftovers == 1 ? "" : "s")") { m.askUninstall() }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(sel.isEmpty)
            }
        } else if m.tab == 1, orphanFlow.phase == .idle, m.orphansScanned, !m.orphans.isEmpty, !m.loading {
            let n = m.orphans.filter { $0.selected }.count
            StickyActionBar {
                BarSummary(title: n == 0 ? "\(m.orphans.count) leftovers found · tick the ones to remove" : "\(n) selected · \(Bytes.format(m.orphans.filter { $0.selected }.reduce(0) { $0 + $1.size }))",
                           detail: removalDestinationText)
            } actions: {
                if n == 0 {
                    Button("Select All") { for i in m.orphans.indices { m.orphans[i].selected = true } }.buttonStyle(.secondary)
                }
                Button(n == 0 ? "Remove Leftovers" : "Remove \(n) Leftover\(n == 1 ? "" : "s")") { m.askRemoveOrphans() }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(n == 0)
            }
        }
    }
}
