// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import SwoopCore

// MARK: - Space Lens

final class SpaceLensModel: ObservableObject {
    @Published var stack: [DiskNode] = []
    @Published var scanning = false
    @Published var count = 0
    @Published var hovered: DiskNode?
    @Published var selectedPath: String?
    let flow = CleanFlow()
    private var cancel = CancelToken()

    init() { flow.after = { [weak self] _ in self?.rescan() } }

    var current: DiskNode? { stack.last }

    func scan(_ url: URL, push: Bool = false) {
        cancel.cancel(); cancel = CancelToken()
        let c = cancel
        scanning = true; count = 0; selectedPath = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let root = SpaceScanner.scan(url, depth: 3, cancel: c) { n in DispatchQueue.main.async { self.count = n } }
            DispatchQueue.main.async {
                guard !c.cancelled else { return }
                if push, !self.stack.isEmpty { self.stack.append(root) } else { self.stack = [root] }
                self.scanning = false
            }
        }
    }

    func open(_ n: DiskNode) {
        guard n.isDirectory else { selectedPath = n.path; return }
        selectedPath = nil
        hovered = nil
        if n.children.isEmpty { scan(URL(fileURLWithPath: n.path), push: true) } else { stack.append(n) }
    }

    func up(to i: Int) { stack = Array(stack.prefix(i + 1)); selectedPath = nil; hovered = nil }

    func rescan() { if let r = stack.first { scan(URL(fileURLWithPath: r.path)) } }

    func stop() { cancel.cancel(); scanning = false }

    var selectedNode: DiskNode? { current?.children.first { $0.path == selectedPath } }

    func trashSelected() {
        guard let n = selectedNode else { return }
        flow.ask(.init(title: "Move “\(n.name)” to the Trash?",
                       message: Prefs.shared.deletePermanently ? "\(Bytes.format(n.size)) will be deleted permanently." : "\(Bytes.format(n.size)) will be moved to the Trash. You can undo this.",
                       confirm: Prefs.shared.deletePermanently ? "Delete" : "Move to Trash",
                       urls: [URL(fileURLWithPath: n.path)], module: "Space Lens", defaultReason: "You chose this in Space Lens.", bytes: n.size))
    }
}

struct SpaceLensView: View {
    @ObservedObject var m: SpaceLensModel
    @ObservedObject private var flow: CleanFlow

    init(m: SpaceLensModel) { self.m = m; self._flow = ObservedObject(wrappedValue: m.flow) }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .spaceLens) {
                Menu {
                    Button("Home Folder") { m.scan(FileManager.default.homeDirectoryForCurrentUser) }
                    Button("Whole Disk") { m.scan(URL(fileURLWithPath: "/")) }
                    Divider()
                    Button("Choose Folder…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        if p.runModal() == .OK, let u = p.url { m.scan(u) }
                    }
                } label: { Text("Map…").font(.system(size: 13, weight: .medium)) }
                .menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 14).frame(height: 28)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            CleanFlowContainer(flow: flow) {
                if m.scanning {
                    ScanningStateView(title: "Measuring…", detail: "\(m.count) items", stop: m.stop)
                } else if let node = m.current {
                    VStack(spacing: 6) {
                        breadcrumb
                        HStack(alignment: .top, spacing: 18) {
                            SunburstView(node: node, hovered: $m.hovered, selectedPath: m.selectedPath) { m.open($0) }
                                .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                            BiggestList(node: node, selectedPath: $m.selectedPath, open: { m.open($0) })
                                .frame(width: 280)
                        }
                        .padding(.horizontal, Theme.pagePadding).padding(.bottom, 16)
                    }
                } else {
                    EmptyStateView(symbol: "circle.circle", title: "Map your disk",
                                   message: "See which folders take the most space, then go inside them.",
                                   button: "Map Home Folder") { m.scan(FileManager.default.homeDirectoryForCurrentUser) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !m.scanning && flow.phase == .idle, let node = m.current {
                StickyActionBar {
                    if let s = m.selectedNode {
                        BarSummary(title: "\(s.name) · \(Bytes.format(s.size))", detail: removalDestinationText)
                    } else {
                        BarSummary(title: "\(node.name) · \(Bytes.format(node.size))", detail: "Select an item in the list to remove it")
                    }
                } actions: {
                    if let s = m.selectedNode, s.isDirectory {
                        Button("Open") { m.open(s) }.buttonStyle(.secondary)
                    }
                    Button("Move to Trash") { m.trashSelected() }
                        .buttonStyle(.primary).disabled(m.selectedNode == nil || m.selectedNode?.name.hasSuffix("smaller items") == true)
                }
            }
        }
        .cleanFlowSheet(flow)
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            ForEach(Array(m.stack.enumerated()), id: \.offset) { i, n in
                if i > 0 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary) }
                Button { m.up(to: i) } label: {
                    Text(i == 0 ? (n.path == NSHomeDirectory() ? "Home" : n.name) : n.name)
                        .font(.system(size: 12, weight: i == m.stack.count - 1 ? .semibold : .regular))
                        .foregroundColor(i == m.stack.count - 1 ? .primary : Theme.dusk)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if let h = m.hovered {
                Text("\(h.name) · \(Bytes.format(h.size))").font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .frame(height: 22)
    }
}

/// One ring segment of the sunburst.
struct SunburstArc {
    let node: DiskNode
    let depth: Int
    let start: Double     // radians, 0 = 12 o'clock, clockwise
    let end: Double
    let color: Color
}

enum SunburstLayout {
    static func arcs(for root: DiskNode, depth maxDepth: Int = 3) -> [SunburstArc] {
        var out: [SunburstArc] = []
        func walk(_ n: DiskNode, depth: Int, start: Double, span: Double, color: Color?) {
            guard depth <= maxDepth, n.size > 0 else { return }
            var a = start
            let kids = n.displayChildren(limit: 24).filter { $0.size > 0 }
            for (i, k) in kids.enumerated() {
                let s = span * Double(k.size) / Double(max(1, n.size))
                guard s > 0.012 else { a += s; continue }
                let base = color ?? Theme.chart[i % Theme.chart.count]
                out.append(SunburstArc(node: k, depth: depth, start: a, end: a + s, color: base))
                if k.isDirectory { walk(k, depth: depth + 1, start: a, span: s, color: base) }
                a += s
            }
        }
        walk(root, depth: 1, start: 0, span: 2 * .pi, color: nil)
        return out
    }
}

/// A clean sunburst: the folder in the middle, its children in the first ring, theirs beyond.
struct SunburstView: View {
    let node: DiskNode
    @Binding var hovered: DiskNode?
    var selectedPath: String?
    let open: (DiskNode) -> Void

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let outer = side / 2 - 4
            let inner = outer * 0.36
            let ring = (outer - inner) / 3
            let arcs = SunburstLayout.arcs(for: node)
            ZStack {
                // Plain shapes rather than Canvas: renders the same everywhere (no Metal needed).
                ForEach(Array(arcs.enumerated()), id: \.offset) { _, a in
                    let r0 = inner + ring * CGFloat(a.depth - 1) + 1.5
                    let highlighted = hovered?.path == a.node.path || selectedPath == a.node.path
                    RingSegment(center: center, inner: r0, outer: r0 + ring - 3, start: a.start, end: a.end)
                        .fill(a.color.opacity(highlighted ? 1.0 : [0.95, 0.68, 0.45][min(2, a.depth - 1)]))
                }
                VStack(spacing: 2) {
                    Text(hovered?.name ?? node.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(Bytes.format(hovered?.size ?? node.size)).font(.system(size: 20, weight: .bold)).monospacedDigit()
                }
                .frame(width: inner * 1.6)
                .position(center)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hovered = hit(p, center: center, inner: inner, ring: ring, arcs: arcs)
                case .ended: hovered = nil
                }
            }
            .onTapGesture(coordinateSpace: .local) { p in
                if let n = hit(p, center: center, inner: inner, ring: ring, arcs: arcs) { open(n) }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func hit(_ p: CGPoint, center: CGPoint, inner: CGFloat, ring: CGFloat, arcs: [SunburstArc]) -> DiskNode? {
        let dx = p.x - center.x, dy = p.y - center.y
        let r = sqrt(dx * dx + dy * dy)
        guard r >= inner else { return nil }
        let depth = Int((r - inner) / ring) + 1
        var angle = atan2(Double(dy), Double(dx)) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        return arcs.first { $0.depth == depth && angle >= $0.start && angle < $0.end }?.node
    }
}

/// One ring segment (angles in radians, 0 = 12 o'clock, clockwise).
struct RingSegment: Shape {
    let center: CGPoint
    let inner: CGFloat
    let outer: CGFloat
    let start: Double
    let end: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let gap = min(0.006, (end - start) / 4)
        p.addArc(center: center, radius: outer, startAngle: .radians(start - .pi / 2 + gap),
                 endAngle: .radians(end - .pi / 2 - gap), clockwise: false)
        p.addArc(center: center, radius: inner, startAngle: .radians(end - .pi / 2 - gap),
                 endAngle: .radians(start - .pi / 2 + gap), clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// The biggest items in the current folder, with a slim bar for each.
struct BiggestList: View {
    let node: DiskNode
    @Binding var selectedPath: String?
    let open: (DiskNode) -> Void

    var body: some View {
        let kids = node.displayChildren(limit: 60)
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(kids.enumerated()), id: \.element.id) { i, n in
                    let selected = selectedPath == n.path
                    Button { selectedPath = selected ? nil : n.path } label: {
                        HStack(spacing: 10) {
                            Circle().fill(Theme.chart[i % Theme.chart.count]).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(n.name).font(.system(size: 12.5, weight: selected ? .semibold : .regular)).lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(Bytes.format(n.size)).font(.system(size: 11.5)).monospacedDigit().foregroundColor(.secondary)
                                }
                                GeometryReader { g in
                                    Capsule().fill(Color.primary.opacity(0.06))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(Theme.chart[i % Theme.chart.count].opacity(0.8))
                                                .frame(width: max(3, g.size.width * CGFloat(Double(n.size) / Double(max(1, node.size)))))
                                        }
                                }
                                .frame(height: 3)
                            }
                            if n.isDirectory {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                                    .onTapGesture { open(n) }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.dusk.opacity(0.12) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open(n) })
                    .contextMenu {
                        if n.isDirectory { Button("Open") { open(n) } }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: n.path)]) }
                    }
                }
            }
            .padding(6)
        }
        .card(padding: 0)
    }
}

// MARK: - Login items

final class LoginItemsModel: ObservableObject {
    @Published var items: [LaunchItem] = []
    @Published var legacy: [String] = []
    @Published var loaded = false

    func load() {
        items = LaunchItems.load()
        loaded = true
        DispatchQueue.global(qos: .utility).async {
            let l = LaunchItems.loginItemNames()
            DispatchQueue.main.async { self.legacy = l }
        }
    }
}

struct LoginItemsView: View {
    @ObservedObject var m: LoginItemsModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .loginItems)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !m.legacy.isEmpty {
                        section("Open at login") {
                            ForEach(Array(m.legacy.enumerated()), id: \.element) { i, name in
                                if i > 0 { Divider() }
                                HStack {
                                    SymbolTile(symbol: "app", size: 26)
                                    Text(name).font(.system(size: 13))
                                    Spacer()
                                    if LaunchItems.isPaxLoginItem(name) {
                                        Text("Protected").font(.system(size: 11)).foregroundColor(.secondary).help(PaxProtection.note)
                                    } else {
                                        Button("Remove") { if LaunchItems.removeLoginItem(name) { m.load() } }.buttonStyle(.secondary)
                                    }
                                }.padding(.vertical, 6)
                            }
                        }
                    }
                    ForEach([LaunchItem.Domain.user, .allUsersAgent, .daemon], id: \.rawValue) { d in
                        let list = m.items.filter { $0.domain == d }
                        if !list.isEmpty {
                            section(d.rawValue) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                                    if i > 0 { Divider() }
                                    LaunchRow(item: item) { m.load() }
                                }
                            }
                        }
                    }
                    if m.loaded && m.items.isEmpty && m.legacy.isEmpty {
                        EmptyStateView(symbol: "power", title: "Nothing starts at login", message: "Your Mac starts clean.").frame(height: 260)
                    }
                }
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StickyActionBar {
                BarSummary(title: "\(m.items.count + m.legacy.count) items start with your Mac",
                           detail: "\(m.items.filter { $0.disabled }.count) turned off · switching one off keeps its file")
            } actions: {
                Button("Refresh") { m.load() }.buttonStyle(.secondary)
                Button("Open Login Items Settings") { Actions.openURLString("x-apple.systempreferences:com.apple.LoginItems-Settings.extension") }
                    .buttonStyle(.primary)
            }
        }
        .onAppear { if !m.loaded { m.load() } }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
            VStack(spacing: 0) { content() }.card(padding: 12)
        }
    }
}

struct LaunchRow: View {
    let item: LaunchItem
    let reload: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label).font(.system(size: 12.5)).lineLimit(1)
                Text(item.program ?? item.path).font(.system(size: 10.5)).foregroundColor(item.programExists ? .secondary : .orange).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if item.isPax {
                Text("Protected").font(.system(size: 11)).foregroundColor(.secondary).help(PaxProtection.note)
            } else {
                if !item.programExists { Text("Program missing").font(.system(size: 11)).foregroundColor(.orange) }
                Toggle("", isOn: Binding(get: { !item.disabled }, set: { on in
                    if let err = LaunchItems.setEnabled(item, on) { Actions.info("Couldn't change \(item.label)", err) }
                    reload()
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).help(item.domain == .daemon ? "Needs an administrator password" : "")
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: { Image(systemName: "arrow.right.circle").foregroundColor(.secondary) }
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Security

final class SecurityModel: ObservableObject {
    @Published var report: SecurityReport?
    @Published var scanning = false
    @Published var showOK = false

    func scan() {
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SecurityScanner.scan()
            DispatchQueue.main.async { self.report = r; self.scanning = false }
        }
    }
}

struct SecurityView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: SecurityModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .security)
            if m.scanning { ScanningStateView(title: "Checking background items and extensions…") }
            else if let r = m.report { results(r) }
            else {
                EmptyStateView(symbol: "checkmark.shield", title: "Check for adware",
                               message: "Looks where adware hides. Takes a few seconds; nothing is removed by itself.", button: "Scan", action: m.scan)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let r = m.report, !m.scanning {
                let bad = r.launch.filter { $0.finding.severity == .suspicious }.count + r.extensions.filter { $0.finding.severity == .suspicious }.count
                StickyActionBar {
                    BarSummary(title: bad == 0 ? "No threats found" : "\(bad) suspicious item\(bad == 1 ? "" : "s")",
                               detail: "Swoop explains every finding · XProtect still runs as usual")
                } actions: {
                    Button("Scan Again") { m.scan() }.buttonStyle(.primary)
                }
            }
        }
        .onAppear { if state.consumeAutoStart(.security) { m.scan() } }
        .onChange(of: state.autoStartToken) { _ in if state.consumeAutoStart(.security) { m.scan() } }
    }

    private func results(_ r: SecurityReport) -> some View {
        let bad = r.launch.filter { $0.finding.severity == .suspicious }.count + r.extensions.filter { $0.finding.severity == .suspicious }.count
        let launch = r.launch.filter { m.showOK || $0.finding.severity != .info }
        let exts = r.extensions.filter { m.showOK || $0.finding.severity != .info }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    SymbolTile(symbol: bad == 0 ? "checkmark.shield.fill" : "exclamationmark.shield.fill", tint: bad == 0 ? Theme.dusk : .red, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bad == 0 ? "Your Mac looks clean" : "\(bad) suspicious item\(bad == 1 ? "" : "s") found")
                            .font(.system(size: 18, weight: .bold))
                        Text(r.xprotectVersion.map { "Apple XProtect \($0) is on too." } ?? "Read why below before removing anything.")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    Spacer()
                    Toggle("Show everything", isOn: $m.showOK).toggleStyle(.switch).controlSize(.small)
                }
                .card()
                if let p = r.proxy {
                    Label("A \(p) is set for your network. If you didn't set it, turn it off in System Settings › Network › Details › Proxies.",
                          systemImage: "network.badge.shield.half.filled")
                        .font(.system(size: 12)).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                        .card()
                }
                if !launch.isEmpty {
                    Text("Background items").font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
                    VStack(spacing: 0) {
                        ForEach(Array(launch.enumerated()), id: \.element.finding.id) { i, pair in
                            if i > 0 { Divider() }
                            FindingRow(finding: pair.finding, extra: pair.item.domain.rawValue) {
                                if pair.finding.isProtected || pair.item.isPax {
                                    Text("Protected").font(.system(size: 11)).foregroundColor(.secondary)
                                } else if pair.finding.severity != .info {
                                    Button("Disable") { if let e = LaunchItems.setEnabled(pair.item, false) { Actions.info("Couldn't disable", e) }; m.scan() }
                                        .buttonStyle(.secondary)
                                    Button("Remove…") {
                                        guard Actions.confirm("Remove \(pair.item.label)?", pair.finding.reasons.joined(separator: "\n"), ok: "Remove", destructive: true) else { return }
                                        if let e = LaunchItems.remove(pair.item, reason: pair.finding.reasons.joined(separator: " ")) { Actions.info("Couldn't remove", e) }
                                        m.scan()
                                    }.buttonStyle(.secondary)
                                }
                            }
                        }
                    }.card(padding: 12)
                }
                if !exts.isEmpty {
                    Text("Browser extensions").font(.system(size: 13, weight: .semibold)).foregroundColor(.secondary)
                    VStack(spacing: 0) {
                        ForEach(Array(exts.enumerated()), id: \.element.finding.id) { i, e in
                            if i > 0 { Divider() }
                            FindingRow(finding: e.finding, extra: e.browser) {
                                Text("Remove it in \(e.browser)").font(.system(size: 11)).foregroundColor(.secondary)
                            }
                        }
                    }.card(padding: 12)
                }
            }
            .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
        }
    }
}

struct FindingRow<Content: View>: View {
    let finding: SecurityFinding
    let extra: String
    @ViewBuilder var actions: Content
    @State private var details = false

    var color: Color {
        switch finding.severity {
        case .info: return Theme.dusk
        case .review: return .orange
        case .suspicious: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(finding.severity.title + " · " + extra).font(.system(size: 11)).foregroundColor(.secondary)
                }
                Spacer()
                HStack(spacing: 6) { actions }
                DetailsToggle(shown: $details)
            }
            if details {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(finding.reasons, id: \.self) { Text("• " + $0).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true) }
                    Text((finding.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 10.5)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .padding(.leading, 18)
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Updates

final class UpdatesModel: ObservableObject {
    @Published var rows: [UpdateChecker.Row] = []
    @Published var running = false
    @Published var checked = false
    @Published var progress = (0, 0)
    @Published var showAll = false

    func check() {
        running = true
        UpdateChecker.check(progress: { d, t in self.progress = (d, t) }) { r in self.rows = r; self.running = false; self.checked = true }
    }
}

struct UpdatesView: View {
    @ObservedObject var state: CleanerState
    @ObservedObject var m: UpdatesModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .updates) {
                if m.checked { Toggle("Show all apps", isOn: $m.showAll).toggleStyle(.switch).controlSize(.small) }
            }
            if m.running {
                ScanningStateView(title: "Checking for updates…", detail: "\(m.progress.0) of \(m.progress.1) apps",
                                  progress: m.progress.1 > 0 ? Double(m.progress.0) / Double(m.progress.1) : nil)
            } else if !m.checked {
                EmptyStateView(symbol: "arrow.down.app", title: "Check for updates",
                               message: "Uses each app's own update feed, the App Store and Homebrew. Swoop never installs anything by itself.",
                               button: "Check", action: m.check)
            } else {
                let list = m.rows.filter { m.showAll || $0.hasUpdate }
                if list.isEmpty {
                    EmptyStateView(symbol: "checkmark.circle", title: "Everything is up to date", message: "\(m.rows.count) apps checked.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, r in
                                if i > 0 { Divider().padding(.leading, 44) }
                                HStack(spacing: 12) {
                                    Image(nsImage: IconCache.icon(for: r.app.path)).resizable().frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.app.name).font(.system(size: 13, weight: .medium))
                                        Text(r.latest.map { "\(r.installed) → \($0)" } ?? "\(r.installed) · no update source")
                                            .font(.system(size: 11)).foregroundColor(r.hasUpdate ? Theme.dusk : .secondary)
                                    }
                                    Spacer()
                                    if let s = r.source { Text(s.rawValue).font(.system(size: 11)).foregroundColor(.secondary) }
                                    if r.hasUpdate { updateButton(r) }
                                }
                                .padding(.vertical, 8).padding(.horizontal, 4)
                            }
                        }
                        .card(padding: 10)
                        .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.checked && !m.running {
                let n = m.rows.filter { $0.hasUpdate }.count
                StickyActionBar {
                    BarSummary(title: n == 0 ? "All up to date" : "\(n) update\(n == 1 ? "" : "s") available", detail: "\(m.rows.count) apps checked")
                } actions: {
                    Button("Check Again") { m.check() }.buttonStyle(.primary)
                }
            }
        }
        .onAppear { if state.consumeAutoStart(.updates) { m.check() } }
        .onChange(of: state.autoStartToken) { _ in if state.consumeAutoStart(.updates) { m.check() } }
    }

    @ViewBuilder func updateButton(_ r: UpdateChecker.Row) -> some View {
        switch r.source {
        case .appStore?:
            Button("App Store") { Actions.openURLString(r.url?.replacingOccurrences(of: "https://", with: "macappstore://") ?? "macappstore://showUpdatesPage") }
                .buttonStyle(.secondary)
        case .homebrew?:
            Button("brew upgrade") {
                let cmd = "brew upgrade --cask \(r.caskToken ?? "")"
                if UpdateChecker.brewPath != nil {
                    AppleScript.run("tell application \"Terminal\" to do script \"\(cmd)\"")
                    AppleScript.run("tell application \"Terminal\" to activate")
                } else {
                    Actions.copy(cmd)
                    Actions.info("Homebrew isn't installed", "The command was copied. Or download the update from \(r.url ?? "the developer's site").")
                }
            }.buttonStyle(.secondary)
        default:
            Button("Open App") { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: r.app.path), configuration: NSWorkspace.OpenConfiguration()) }
                .buttonStyle(.secondary)
                .help("Sparkle apps offer the update when they open (or via the app menu › Check for Updates).")
        }
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @State private var tick = 0
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .maintenance)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(MaintenanceTask.all.enumerated()), id: \.element.id) { i, t in
                        if i > 0 { Divider().padding(.leading, 44) }
                        Button { selected = selected == t.id ? nil : t.id } label: {
                            HStack(alignment: .top, spacing: 12) {
                                SymbolTile(symbol: t.needsAdmin ? "lock" : "wrench.adjustable", size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(t.title).font(.system(size: 13, weight: .medium))
                                    Text(t.explanation).font(.system(size: 11.5)).foregroundColor(.secondary)
                                        .lineLimit(selected == t.id ? nil : 1).fixedSize(horizontal: false, vertical: true)
                                    if let d = MaintenanceLog.lastRun(t.id) {
                                        Text("Last run \(d.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 10.5)).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: selected == t.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected == t.id ? Theme.dusk : .secondary.opacity(0.5))
                            }
                            .padding(.vertical, 9).padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .card(padding: 10)
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                .id(tick)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let t = MaintenanceTask.all.first { $0.id == selected }
            StickyActionBar {
                BarSummary(title: t?.title ?? "Choose a task", detail: t?.needsAdmin == true ? "Asks for your administrator password" : "Tasks with a lock ask for your password")
            } actions: {
                Button(t.map { "Run \($0.title)" } ?? "Run") { if let t = t { Maintenance.run(t); tick += 1 } }
                    .buttonStyle(.primary).disabled(t == nil)
            }
        }
    }
}

// MARK: - Privacy

struct PrivacyView: View {
    @State private var chosen = Set<String>()
    @StateObject private var flow = CleanFlow()

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .privacy)
            CleanFlowContainer(flow: flow) {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(PrivacyCleaner.items.enumerated()), id: \.element.id) { i, item in
                            if i > 0 { Divider().padding(.leading, 34) }
                            let existing = PrivacyCleaner.existing(item)
                            HStack(alignment: .top, spacing: 12) {
                                CheckCircle(on: Binding(get: { chosen.contains(item.id) }, set: { v in if v { chosen.insert(item.id) } else { chosen.remove(item.id) } }))
                                    .disabled(existing.isEmpty).opacity(existing.isEmpty ? 0.4 : 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.system(size: 13, weight: .medium))
                                    Text(item.explanation).font(.system(size: 11.5)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                                    if existing.isEmpty { Text("Nothing found (or Full Disk Access is needed).").font(.system(size: 10.5)).foregroundColor(.secondary) }
                                    if let b = PrivacyCleaner.runningBrowser(item) { Text("Quit \(b) first.").font(.system(size: 10.5)).foregroundColor(.orange) }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 9).padding(.horizontal, 4)
                        }
                    }
                    .card(padding: 10)
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if flow.phase == .idle {
                StickyActionBar {
                    BarSummary(title: chosen.isEmpty ? "Nothing selected" : "\(chosen.count) selected", detail: removalDestinationText)
                } actions: {
                    Button(chosen.isEmpty ? "Clear" : "Clear \(chosen.count) Item\(chosen.count == 1 ? "" : "s")") { clear() }
                        .buttonStyle(.primary).disabled(chosen.isEmpty)
                }
            }
        }
        .cleanFlowSheet(flow)
    }

    private func clear() {
        let items = PrivacyCleaner.items.filter { chosen.contains($0.id) }
        if let running = items.compactMap({ PrivacyCleaner.runningBrowser($0) }).first {
            Actions.info("Quit \(running) first", "Its history file is in use while it's open.")
            return
        }
        var reasons: [URL: String] = [:]
        var urls: [URL] = []
        for i in items { for u in PrivacyCleaner.existing(i) { urls.append(u); reasons[u] = i.explanation } }
        guard !urls.isEmpty else { return }
        let bytes = urls.reduce(Int64(0)) { $0 + Sizer.size(of: $1) }
        flow.after = { _ in chosen = [] }
        flow.ask(.init(title: "Clear \(items.count) privacy item\(items.count == 1 ? "" : "s")?",
                       message: Prefs.shared.deletePermanently ? "These files will be deleted permanently." : "These files will be moved to the Trash. You can undo this.",
                       confirm: "Clear", urls: urls, reasons: reasons, module: "Privacy", defaultReason: "Privacy clean-up", bytes: bytes))
    }
}

// MARK: - Cloud storage

final class CloudStorageModel: ObservableObject {
    @Published var driveUsage: CloudUsage?
    @Published var driveFiles: [CloudFile] = []
    @Published var icloudUsage: CloudUsage?
    @Published var icloudFiles: [CloudFile] = []
    @Published var loading = false

    func load() {
        loading = true
        let c = CloudManager.shared
        if c.drive.isSignedIn {
            c.drive.usage { u in DispatchQueue.main.async { self.driveUsage = u } }
            c.drive.largeFiles { f in DispatchQueue.main.async { self.driveFiles = f } }
        }
        if c.icloud.isSignedIn {
            c.icloud.usage { u in DispatchQueue.main.async { self.icloudUsage = u } }
            c.icloud.largeFiles { f in DispatchQueue.main.async { self.icloudFiles = f; self.loading = false } }
        } else { loading = false }
    }
}

struct CloudStorageView: View {
    @StateObject private var m = CloudStorageModel()
    @ObservedObject private var drive = CloudManager.shared.drive
    @State private var driveDetails = false
    @State private var icloudDetails = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .cloud)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            SymbolTile(symbol: "externaldrive.connected.to.line.below", size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Google Drive").font(.system(size: 14, weight: .semibold))
                                Text(drive.isSignedIn ? (drive.accountName ?? "Signed in") : "Not signed in").font(.system(size: 11)).foregroundColor(.secondary)
                            }
                            Spacer()
                            if drive.isSignedIn {
                                if !m.driveFiles.isEmpty { DetailsToggle(shown: $driveDetails) }
                                Button("Sign Out") { drive.signOut(); m.driveUsage = nil; m.driveFiles = [] }.buttonStyle(.secondary)
                            } else {
                                Button(drive.signingIn ? "Waiting for browser…" : "Sign In") { drive.signIn() }.buttonStyle(.primarySmall).disabled(drive.signingIn)
                            }
                        }
                        if let u = m.driveUsage { UsageBar(usage: u, trashLabel: "in Drive's Trash") }
                        if driveDetails { ForEach(m.driveFiles.prefix(25)) { f in CloudFileRow(file: f) } }
                    }.card()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            SymbolTile(symbol: "icloud", size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("iCloud Drive").font(.system(size: 14, weight: .semibold))
                                if let u = m.icloudUsage {
                                    Text("\(Bytes.format(u.used)) in iCloud Drive · \(Bytes.format(u.inTrash ?? 0)) on this Mac").font(.system(size: 11)).foregroundColor(.secondary)
                                } else {
                                    Text(CloudManager.shared.icloud.isSignedIn ? "On" : "Not turned on for this Mac").font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            if !m.icloudFiles.isEmpty { DetailsToggle(shown: $icloudDetails) }
                            Button("Open Folder") { CloudManager.shared.openICloudFolder() }.buttonStyle(.secondary)
                        }
                        if icloudDetails { ForEach(m.icloudFiles.prefix(25)) { f in CloudFileRow(file: f) } }
                    }.card()
                    Text("Swoop only reads your cloud storage. Dropbox and OneDrive are coming next.")
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StickyActionBar {
                BarSummary(title: m.loading ? "Loading…" : "Cloud storage", detail: "Read-only · nothing in the cloud is deleted")
            } actions: {
                Button("Refresh") { m.load() }.buttonStyle(.primary)
            }
        }
        .onAppear { m.load() }
    }
}

struct UsageBar: View {
    let usage: CloudUsage
    let trashLabel: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let f = usage.fraction { ProgressView(value: f).tint(f > 0.9 ? .red : Theme.dusk) }
            Text("\(Bytes.format(usage.used)) used" + (usage.limit.map { " of \(Bytes.format($0))" } ?? "")
                 + ((usage.inTrash ?? 0) > 0 ? " · \(Bytes.format(usage.inTrash ?? 0)) \(trashLabel)" : ""))
                .font(.system(size: 11)).foregroundColor(.secondary)
        }
    }
}

struct CloudFileRow: View {
    let file: CloudFile
    var body: some View {
        HStack {
            Image(systemName: "doc").foregroundColor(.secondary)
            Text(file.name).font(.system(size: 12)).lineLimit(1)
            Spacer()
            Text(file.size.map { Bytes.format($0) } ?? "").font(.system(size: 11)).monospacedDigit().foregroundColor(.secondary)
            if let w = file.webURL { Button("Open") { Actions.openURLString(w) }.buttonStyle(.link) }
            if let l = file.localPath {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: l)]) } label: { Image(systemName: "arrow.right.circle") }.buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - Battery

struct BatteryView: View {
    @State private var health: BatteryHealth?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(module: .battery)
            if !loaded { ScanningStateView(title: "Reading the battery…") }
            else if let b = health {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            stat(b.healthPercent.map { "\($0)%" } ?? "—", "Maximum capacity", warn: (b.healthPercent ?? 100) < 80)
                            stat(b.cycleCount.map { "\($0)" } ?? "—", "Charge cycles")
                            stat(b.currentCharge.map { "\($0)%" } ?? "—", b.isCharging ? "Charging" : "Charge now")
                        }
                        VStack(spacing: 0) {
                            if let c = b.condition { row("Condition", c, warn: c != "Normal") }
                            if let t = b.temperatureC { Divider(); row("Temperature", String(format: "%.1f °C", t)) }
                        }.card(padding: 12)
                        Text("Batteries count as worn below 80%. Optimised Battery Charging (System Settings › Battery) slows wear.")
                            .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                }
            } else {
                EmptyStateView(symbol: "battery.0", title: "No battery", message: "This Mac doesn't have one.", button: "Check Again") { load() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if loaded && health != nil {
                StickyActionBar {
                    BarSummary(title: "Read from the battery's controller", detail: "No settings are changed")
                } actions: { Button("Refresh") { load() }.buttonStyle(.primary) }
            }
        }
        .onAppear { if !loaded { load() } }
    }

    private func stat(_ v: String, _ label: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(v).font(.system(size: 26, weight: .bold)).monospacedDigit().foregroundColor(warn ? .orange : .primary)
            Text(label).font(.system(size: 11)).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func row(_ k: String, _ v: String, warn: Bool = false) -> some View {
        HStack { Text(k).font(.system(size: 13)); Spacer(); Text(v).font(.system(size: 13)).foregroundColor(warn ? .orange : .secondary) }
            .padding(.vertical, 8)
    }

    func load() {
        loaded = false
        DispatchQueue.global(qos: .userInitiated).async {
            let b = BatteryReader.read()
            DispatchQueue.main.async { health = b; loaded = true }
        }
    }
}

// MARK: - Restore

struct RestoreView: View {
    @ObservedObject private var remover = FileRemover.shared
    @State private var open: Set<Int> = [0]

    var body: some View {
        let sessions = Array(remover.log.sessions().prefix(100))
        VStack(spacing: 0) {
            ModuleHeader(module: .restore)
            if remover.log.records.isEmpty {
                EmptyStateView(symbol: "arrow.uturn.backward", title: "Nothing removed yet",
                               message: "Everything Swoop removes shows up here, ready to put back.", button: "Open Smart Scan") { CleanerWindow.show(.smartScan) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(sessions.enumerated()), id: \.offset) { i, session in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 12) {
                                    SymbolTile(symbol: "clock.arrow.circlepath", size: 30)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(session.first?.module ?? "").font(.system(size: 13.5, weight: .semibold))
                                        Text("\(session.first?.date.formatted(date: .abbreviated, time: .shortened) ?? "") · \(session.count) item\(session.count == 1 ? "" : "s") · \(Bytes.format(session.reduce(0) { $0 + $1.size }))")
                                            .font(.system(size: 11)).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if session.contains(where: { $0.canRestore }) {
                                        Button("Put Back All") { restore(session.filter { $0.canRestore }) }.buttonStyle(.secondary)
                                    }
                                    DetailsToggle(shown: Binding(get: { open.contains(i) }, set: { v in if v { open.insert(i) } else { open.remove(i) } }))
                                }
                                if open.contains(i) {
                                    VStack(spacing: 0) {
                                        ForEach(session) { r in
                                            Divider().padding(.leading, 42)
                                            HStack {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text((r.originalPath as NSString).lastPathComponent).font(.system(size: 12.5)).lineLimit(1)
                                                    Text((r.originalPath as NSString).abbreviatingWithTildeInPath).font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                                                }
                                                Spacer()
                                                Text(Bytes.format(r.size)).font(.system(size: 11)).foregroundColor(.secondary)
                                                WhySafe(note: r.reason)
                                                if r.restored { Text("Put back").font(.system(size: 11)).foregroundColor(Theme.dusk) }
                                                else if r.canRestore { Button("Put Back") { restore([r]) }.buttonStyle(.secondary) }
                                                else { Text(r.trashedPath == nil ? "Deleted" : "—").font(.system(size: 11)).foregroundColor(.secondary) }
                                            }
                                            .padding(.vertical, 6).padding(.leading, 42)
                                        }
                                    }.padding(.top, 6)
                                }
                            }
                            .card(padding: 14)
                        }
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 18)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let last = sessions.first, last.contains(where: { $0.canRestore }) {
                StickyActionBar {
                    BarSummary(title: "Last clean-up: \(last.first?.module ?? "")", detail: "\(last.filter { $0.canRestore }.count) items can be put back")
                } actions: {
                    Button("Put Back Last Clean-up") { restore(last.filter { $0.canRestore }) }.buttonStyle(.primary)
                }
            }
        }
    }

    func restore(_ records: [RemovalRecord]) {
        var errors: [String] = []
        for r in records { if let e = remover.restore(r) { errors.append("\((r.originalPath as NSString).lastPathComponent): \(e)") } }
        if errors.isEmpty { Notifier.show("Restored \(records.count) item\(records.count == 1 ? "" : "s")") }
        else { Actions.info("Some items couldn't be restored", errors.prefix(8).joined(separator: "\n")) }
    }
}
