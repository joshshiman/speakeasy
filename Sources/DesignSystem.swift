import AppKit

enum JaraStyle {
    enum Color {
        static let canvas = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1)
        static let sidebar = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        static let surface = NSColor.white
        static let surfaceMuted = NSColor(srgbRed: 0.97, green: 0.97, blue: 0.97, alpha: 1)
        static let border = NSColor(srgbRed: 0.89, green: 0.89, blue: 0.89, alpha: 1)
        static let borderStrong = NSColor(srgbRed: 0.83, green: 0.83, blue: 0.83, alpha: 1)
        static let ink = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1)
        static let secondaryInk = NSColor(srgbRed: 0.32, green: 0.32, blue: 0.32, alpha: 1)
        static let mutedInk = NSColor(srgbRed: 0.50, green: 0.50, blue: 0.50, alpha: 1)
        static let green = NSColor(srgbRed: 0.37, green: 0.49, blue: 0.24, alpha: 1)
        static let greenSoft = NSColor(srgbRed: 0.86, green: 0.90, blue: 0.81, alpha: 1)
        static let greenWash = NSColor(srgbRed: 0.91, green: 0.94, blue: 0.87, alpha: 1)
        static let red = NSColor(srgbRed: 0.78, green: 0.20, blue: 0.20, alpha: 1)
    }

    enum Font {
        static let wordmark = NSFont(name: "Georgia", size: 20)
            ?? NSFont.systemFont(ofSize: 20, weight: .medium)
        static let micro = NSFont.systemFont(ofSize: 10, weight: .semibold)
        static let body = NSFont.systemFont(ofSize: 13, weight: .regular)
        static let bodyMedium = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let title = NSFont.systemFont(ofSize: 23, weight: .semibold)
        static let editor = NSFont.systemFont(ofSize: 15, weight: .regular)
    }

    static func panel(_ view: NSView, fill: NSColor = Color.surface) {
        view.wantsLayer = true
        view.layer?.backgroundColor = fill.cgColor
        view.layer?.cornerRadius = 12
        view.layer?.borderWidth = 1
        view.layer?.borderColor = Color.border.cgColor
    }

    static func button(_ button: NSButton, role: ButtonRole = .secondary) {
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.borderWidth = role == .ghost ? 0 : 1
        button.layer?.borderColor = Color.borderStrong.cgColor
        button.layer?.backgroundColor = role == .primary
            ? Color.ink.cgColor
            : role == .danger
                ? NSColor(srgbRed: 1, green: 0.94, blue: 0.94, alpha: 1).cgColor
                : Color.surface.cgColor
        button.contentTintColor = role == .primary
            ? .white
            : role == .danger ? Color.red : Color.secondaryInk
        button.controlSize = .small
        button.font = Font.bodyMedium
    }

    enum ButtonRole {
        case primary
        case secondary
        case ghost
        case danger
    }
}

final class JaraPageRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 6, dy: 2)
        JaraStyle.Color.greenWash.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        JaraStyle.Color.green.setFill()
        NSRect(x: rect.minX, y: rect.minY + 6, width: 2, height: max(4, rect.height - 12)).fill()
    }

    override var isEmphasized: Bool {
        get { false }
        set { }
    }
}
