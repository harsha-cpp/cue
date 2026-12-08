import SwiftUI
import AppKit

extension Color {
    static let brand = Color(nsColor: NSColor(name: "CueDeskBrand") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.20, green: 0.55, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.13, green: 0.40, blue: 0.31, alpha: 1)
    })

    static let workspaceSurface = workspaceColor(light: 0xF7F9F8, dark: 0x161B1A)
    static let workspaceCard = workspaceColor(light: 0xFFFFFF, dark: 0x202725)
    static let workspaceDivider = workspaceColor(light: 0xDCE4E1, dark: 0x35413D)
    static let workspaceAccent = workspaceColor(light: 0x22654F, dark: 0x98DCC0)
    static let workspaceActionText = workspaceColor(light: 0xFFFFFF, dark: 0x142A22)

    private static func workspaceColor(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

struct PanelActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .foregroundStyle(enabled ? Color.workspaceActionText : .secondary)
            .background(enabled ? Color.workspaceAccent : Color.workspaceDivider.opacity(0.55),
                        in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct BrandMark: View {
    var size: CGFloat = 40
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        shape
            .fill(LinearGradient(colors: [Color(red: 0.22, green: 0.39, blue: 0.33), Color(red: 0.08, green: 0.19, blue: 0.16)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "waveform").font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(Color(red: 0.82, green: 0.93, blue: 0.77)))
            .overlay(shape.strokeBorder(.white.opacity(0.08)))
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            .accessibilityHidden(true)
    }
}

struct StatusIndicator: View {
    let phase: Phase
    var body: some View {
        HStack(spacing: 6) {
            if phase == .connecting {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(phase == .connecting ? "Connecting…" : phase.rawValue)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
    private var color: Color {
        switch phase {
        case .listening: return .green
        case .paused: return .orange
        default: return .secondary
        }
    }
}

struct LevelMeter: View {
    let level: Double
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5, id: \.self) { bar in
                Capsule()
                    .fill(level > Double(bar) * 0.18 + 0.02 ? Color.green : Color.primary.opacity(0.15))
                    .frame(width: 3, height: CGFloat(4 + bar * 2))
            }
        }
        .frame(height: 12, alignment: .bottom)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityElement()
        .accessibilityLabel("Call audio level")
        .accessibilityValue(Text("\(Int(level * 100)) percent"))
    }
}

struct Notice: View {
    let text: String
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.orange.opacity(0.1), in: shape)
        .overlay(shape.strokeBorder(Color.orange.opacity(0.22)))
    }
}

/// Lets a custom header move its window, since the live panel hides the system title bar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// A grouped surface for the home screen.
struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.workspaceCard, in: shape)
            .overlay(shape.strokeBorder(Color.workspaceDivider.opacity(0.8)))
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The one primary action on the home screen.
struct StartButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        configuration.label
            .foregroundStyle(enabled ? Color.workspaceActionText : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(enabled ? Color.workspaceAccent : Color.workspaceDivider.opacity(0.6), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08)))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}

/// A small capsule label for state such as Sample or On demand.
struct Chip: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// A compact tappable tile for secondary tools.
struct ToolTile: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.workspaceAccent)
                    .frame(width: 18)
                Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(Color.primary.opacity(hovering && enabled ? 0.06 : 0.025), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
    }
}

struct ToolButton: View {
    let symbol: String
    let help: String
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    init(symbol: String, help: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.symbol = symbol; self.help = help; self.tint = tint; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(enabled ? (tint ?? (hovering ? .primary : .secondary)) : Color.secondary.opacity(0.4))
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering && enabled ? 0.08 : 0)))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
