import AppKit

/// A handle's window: borderless, transparent, and the only part of the pane
/// that is not click-through.
///
/// It is an `NSPanel` rather than a bare `NSWindow` for one reason: the
/// `.nonactivatingPanel` style. Clicking a plain borderless window of an
/// inactive app activates that app, which would take focus out of the editor —
/// the exact thing the click-through pane exists to avoid. With this style the
/// drag starts, the pane moves, and the caret in the editor stays where it was.
///
/// `sharingType = .none` matters as much here as on the pane: a handle in a
/// screen share would give the game away.
final class PaneHandleWindow: NSPanel {

    init(size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        sharingType = .none
        // Deliberately *not* `isFloatingPanel`: that setter forces the level to
        // `.floating`, which is below the shielding-level pane, so both handles
        // would be drawn behind it and never seen. The level is set directly and
        // must stay the last word on the subject.
        level = PaneLevel.handle
        // Panels hide themselves when the app deactivates. The pane does not,
        // so neither may its handles.
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One handle's view: a glyph, a cursor, and drag callbacks.
///
/// Tracking areas with `.activeAlways` are why the handles can fade in on hover
/// with no Accessibility permission and no global event monitor — the design
/// note in DESIGN-FLOW relies on exactly this.
final class PaneHandleView: NSView {

    enum Kind {
        case resize
        case move
    }

    let kind: Kind

    /// Fired true on enter/move, false on exit.
    var onHover: ((Bool) -> Void)?
    var onDragBegin: (() -> Void)?
    /// Cumulative offset from where the mouse went down, in screen points.
    var onDrag: ((CGFloat, CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    var glyphColor = NSColor.white.withAlphaComponent(0.8) {
        didSet { needsDisplay = true }
    }

    /// Inset of the glyph inside the view. The resize view is the handle plus a
    /// 2pt cursor frame, so its glyph is drawn 2pt in from each edge.
    var glyphInset: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    private var tracking: NSTrackingArea?
    private var dragStart: NSPoint = .zero
    private var isDragging = false

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("PaneHandleView is built in code") }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    // The first click after switching apps should start the drag, not be eaten.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    // MARK: Cursor

    /// Cursor rects only apply to the key window, and no pane window is ever
    /// key, so the cursor is also set explicitly from the tracking callbacks.
    /// Belt and braces: whichever one AppKit honours, the crosshair appears.
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    private var cursor: NSCursor {
        switch kind {
        case .resize: return .crosshair
        case .move:   return isDragging ? .closedHand : .openHand
        }
    }

    private func applyCursor() {
        cursor.set()
    }

    // MARK: Tracking

    override func mouseEntered(with event: NSEvent) {
        applyCursor()
        onHover?(true)
    }

    override func mouseMoved(with event: NSEvent) {
        applyCursor()
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging { onHover?(false) }
    }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        if kind == .move, event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        dragStart = NSEvent.mouseLocation
        isDragging = true
        applyCursor()
        onDragBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let now = NSEvent.mouseLocation
        onDrag?(now.x - dragStart.x, now.y - dragStart.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        applyCursor()
        onDragEnd?()
        // The pointer is still on the handle, so keep it up for another beat.
        onHover?(true)
    }

    // MARK: Glyph

    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: glyphInset, dy: glyphInset)
        guard area.width > 4, area.height > 4 else { return }

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()

        glyphColor.setStroke()

        switch kind {
        case .resize:
            drawResizeGlyph(in: area.insetBy(dx: 3, dy: 3))
        case .move:
            drawMoveGlyph(in: area.insetBy(dx: 4, dy: 4))
        }
    }

    /// Three diagonals, as v1 drew them (`Pane.swift:184-192`).
    private func drawResizeGlyph(in rect: NSRect) {
        let line = NSBezierPath()
        line.lineWidth = 1.5
        line.lineCapStyle = .round
        let span = min(rect.width, rect.height)
        for offset in [CGFloat(0), 5, 10] where offset < span {
            line.move(to: NSPoint(x: rect.minX + offset, y: rect.maxY))
            line.line(to: NSPoint(x: rect.maxX, y: rect.minY + offset))
        }
        line.stroke()
    }

    /// A small four-way arrow: the conventional "drag me" for a whole object,
    /// as opposed to the corner's "resize me".
    private func drawMoveGlyph(in rect: NSRect) {
        let cx = rect.midX
        let cy = rect.midY
        let arm = min(rect.width, rect.height) / 2
        let head = arm * 0.45
        let line = NSBezierPath()
        line.lineWidth = 1.4
        line.lineCapStyle = .round
        line.lineJoinStyle = .round

        // Vertical and horizontal shafts.
        line.move(to: NSPoint(x: cx, y: cy - arm))
        line.line(to: NSPoint(x: cx, y: cy + arm))
        line.move(to: NSPoint(x: cx - arm, y: cy))
        line.line(to: NSPoint(x: cx + arm, y: cy))

        // Arrowheads.
        for (dx, dy) in [(CGFloat(0), CGFloat(1)), (0, -1), (1, 0), (-1, 0)] {
            let tip = NSPoint(x: cx + dx * arm, y: cy + dy * arm)
            line.move(to: tip)
            line.line(to: NSPoint(x: tip.x - dx * head + dy * head, y: tip.y - dy * head - dx * head))
            line.move(to: tip)
            line.line(to: NSPoint(x: tip.x - dx * head - dy * head, y: tip.y - dy * head + dx * head))
        }
        line.stroke()
    }
}

/// The ghost outlines shown while the move handle is dragging: where
/// *Under camera* and *Bottom* would put the pane.
///
/// It is a window rather than a layer in the pane because the pane is the thing
/// being dragged — its outline has to stand still while the pane moves.
final class PaneGhostWindow: NSWindow {

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        sharingType = .none
        level = PaneLevel.ghost
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PaneGhostView: NSView {

    private var targets: [(frame: CGRect, active: Bool)] = []
    private var radius: CGFloat = 22

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Frames are in the ghost window's own coordinates.
    func show(targets: [(frame: CGRect, active: Bool)], radius: CGFloat) {
        self.targets = targets
        self.radius = radius
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for target in targets {
            let rect = target.frame
            guard rect.width > 1, rect.height > 1 else { continue }
            let path = NSBezierPath(
                roundedRect: rect.insetBy(dx: 1, dy: 1),
                xRadius: radius,
                yRadius: radius
            )
            path.lineWidth = target.active ? 2 : 1
            path.setLineDash(target.active ? [7, 4] : [4, 5], count: 2, phase: 0)
            (target.active
                ? NSColor.white.withAlphaComponent(0.9)
                : NSColor.white.withAlphaComponent(0.3)).setStroke()
            path.stroke()
        }
    }
}
