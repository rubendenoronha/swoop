// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI

/// Swoop's look: quiet background, soft rounded cards, large bold titles, one accent colour.
enum Theme {
    /// Brand Dusk #4A5A82: the accent everywhere except Shield.
    static let dusk = Color(red: 0x4A / 255, green: 0x5A / 255, blue: 0x82 / 255)
    /// Shield's accent, Twilight mauve #7C6585.
    static let twilight = Color(red: 0x7C / 255, green: 0x65 / 255, blue: 0x85 / 255)
    static let radius: CGFloat = 14
    static let pagePadding: CGFloat = 28

    /// Soft palette for charts (Space Lens), built around Dusk and Twilight.
    static let chart: [Color] = [
        Color(red: 0.29, green: 0.35, blue: 0.51), Color(red: 0.49, green: 0.40, blue: 0.52),
        Color(red: 0.42, green: 0.55, blue: 0.69), Color(red: 0.36, green: 0.55, blue: 0.60),
        Color(red: 0.62, green: 0.52, blue: 0.66), Color(red: 0.55, green: 0.62, blue: 0.80),
        Color(red: 0.72, green: 0.63, blue: 0.48), Color(red: 0.50, green: 0.66, blue: 0.62),
    ]

    /// The lowercase "swoop" wordmark face: Fraunces when installed, else the system serif.
    static func wordmark(_ size: CGFloat) -> Font {
        if NSFont(name: "Fraunces", size: size) != nil { return .custom("Fraunces", size: size).weight(.semibold) }
        return .system(size: size, weight: .semibold, design: .serif)
    }

    static var cardFill: Color { Color(nsColor: .controlBackgroundColor) }
    static var pageBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var hairline: Color { Color.primary.opacity(0.07) }
}

// MARK: - Page header

/// Large bold title, one short subtitle line, optional trailing controls.
struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 26, weight: .bold)).lineLimit(1)
                Text(subtitle).font(.system(size: 13)).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.top, 30)
        .padding(.bottom, 16)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

// MARK: - Cards

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Theme.cardFill)
                    .shadow(color: .black.opacity(0.05), radius: 2, x: 0, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardBackground(padding: padding)) }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.dusk
    var large = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 14 : 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, large ? 22 : 14)
            .frame(height: large ? 36 : 28)
            .background(Capsule().fill(tint.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.primary.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 14)
            .frame(height: large ? 36 : 28)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.06)))
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var primarySmall: PrimaryButtonStyle { PrimaryButtonStyle(large: false) }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

// MARK: - Sticky action bar

/// The bar pinned to the bottom of every cleaner page: a short summary on the left, the
/// primary action on the right. Always visible, never scrolled away.
struct StickyActionBar<Leading: View, Actions: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(spacing: 12) {
                leading
                Spacer(minLength: 12)
                actions
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}

/// Two-line summary used on the left of the action bar.
struct BarSummary: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1)
            Text(detail).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        }
    }
}

// MARK: - States

/// Empty / start state: a soft symbol, a title, one line and one primary button.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var button: String?
    var tint: Color = Theme.dusk
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundColor(tint)
                .frame(width: 84, height: 84)
                .background(Circle().fill(tint.opacity(0.10)))
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(message).font(.system(size: 13)).foregroundColor(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            if let b = button, let a = action {
                Button(b, action: a).buttonStyle(PrimaryButtonStyle(tint: tint)).keyboardShortcut(.defaultAction).padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanningStateView: View {
    let title: String
    var detail: String = ""
    var progress: Double?
    var stop: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            if let p = progress {
                ProgressView(value: p).progressViewStyle(.linear).tint(Theme.dusk).frame(width: 260)
            } else {
                ProgressView().controlSize(.large)
            }
            Text(title).font(.system(size: 17, weight: .semibold))
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 420)
            }
            if let s = stop { Button("Stop", action: s).buttonStyle(.secondary).padding(.top, 4) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Done" state after a clean-up, with Undo (puts everything back from the Trash).
struct DoneStateView: View {
    let title: String
    let message: String
    var canUndo: Bool
    var undo: () -> Void
    var done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: "checkmark")
                .font(.system(size: 30, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 72, height: 72)
                .background(Circle().fill(Theme.dusk))
            Text(title).font(.system(size: 22, weight: .bold))
            Text(message).font(.system(size: 13)).foregroundColor(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if canUndo { Button("Undo", action: undo).buttonStyle(SecondaryButtonStyle(large: true)) }
                Button("Done", action: done).buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }.padding(.top, 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Show details" / "Hide details" disclosure link.
struct DetailsToggle: View {
    @Binding var shown: Bool
    var count: Int?
    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { shown.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(shown ? "Hide details" : (count.map { "Show \($0) item\($0 == 1 ? "" : "s")" } ?? "Show details"))
                Image(systemName: "chevron.down").rotationEffect(.degrees(shown ? 180 : 0))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Theme.dusk)
        }
        .buttonStyle(.plain)
    }
}

/// A small rounded symbol tile used in rows and cards.
struct SymbolTile: View {
    let symbol: String
    var tint: Color = Theme.dusk
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundColor(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(tint.opacity(0.12)))
    }
}

/// Native window/sidebar material behind SwiftUI content.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

/// Settings pages: big title + one line, then the grouped form.
struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: title, subtitle: subtitle)
            content
        }
    }
}

/// Keeps a window compact: never full screen, zoom goes back to the default size, and a
/// restored frame is clamped so it never fills the screen.
final class CompactWindowDelegate: NSObject, NSWindowDelegate {
    let defaultSize: NSSize
    init(defaultSize: NSSize) { self.defaultSize = defaultSize }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        let screen = window.screen?.visibleFrame ?? newFrame
        let w = min(defaultSize.width, screen.width * 0.9), h = min(defaultSize.height, screen.height * 0.9)
        return NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
    }

    static func clamp(_ window: NSWindow, defaultSize: NSSize) {
        guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = window.frame
        let maxW = screen.width * 0.9, maxH = screen.height * 0.9
        if f.width > maxW || f.height > maxH || f.width < 200 {
            f.size = NSSize(width: min(defaultSize.width, maxW), height: min(defaultSize.height, maxH))
            window.setFrame(f, display: false)
            window.center()
        } else if !screen.intersects(f) {
            window.center()
        }
    }
}
