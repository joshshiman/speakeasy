import AppKit

/// Window levels, in one place because they are load-bearing.
///
/// The pane sits at `CGShieldingWindowLevel`, above the screen saver, above the
/// menu bar, above a full-screen Keynote — that is what makes it visible while
/// presenting and invisible to every screen-sharing tool (with
/// `sharingType = .none`).
///
/// The two handles therefore cannot be at `.floating`: window levels are
/// global, and a `.floating` window would sit *behind* the shielding-level
/// pane, i.e. invisible. "Above the pane" means "one level above the pane's
/// level", which is what these are. The ghost outlines go one higher again so
/// the snap target is readable over the pane while it is being dragged.
public enum PaneLevel {
    public static let pane = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    public static let handle = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
    public static let ghost = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 2)
}

/// The floating pane window.
///
/// Three properties cannot be "simplified":
///
///  * `sharingType = .none` is what makes the window invisible to Zoom, Teams,
///    Meet, QuickTime and `screencapture`.
///  * `isOpaque = false` plus `backgroundColor = .clear` lets the glass sample
///    the desktop behind the window. An opaque window makes the material sample
///    the window itself and you get a flat slab.
///  * `canBecomeKey`/`canBecomeMain` are false, so the pane can never take focus
///    from the editor mid-sentence.
///
/// The body is click-through (`ignoresMouseEvents = true`); the two handle
/// windows are the only parts of the pane that ever receive a click.
public final class PaneWindow: NSWindow {

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 170),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        sharingType = .none
        level = PaneLevel.pane
        // The pane is dark glass and its type is light (that is what
        // `RenderStyle.textColor` defaults to). The material has to agree, or
        // Liquid Glass renders light frosted glass over a bright desktop and the
        // text disappears into it. This is a property of the pane, not a theme.
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // The pane moves only when a handle says so. A background drag would be
        // an accidental grab, which is exactly the awkwardness being fixed.
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

/// Root view of the pane. Purely visual: it forwards nothing and swallows
/// nothing, so the window's `ignoresMouseEvents` is the single place that says
/// "the editor keeps focus".
final class PaneHostView: NSView {
    /// Kept for a future non-click-through mode; the scroll wheel reaches the
    /// app behind the pane today, which is what the presenter expects.
    var onScrollWheel: ((NSEvent) -> Void)?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if let onScrollWheel {
            onScrollWheel(event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
