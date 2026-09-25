// The notes pane: a click-through, always-on-top window that screen-sharing
// tools cannot capture.
//
// Two things here are load-bearing and should not be "simplified":
//
//  * sharingType = .none is what makes the window invisible to Zoom, Teams,
//    Meet, QuickTime and screencapture.
//  * backgroundColor = .clear plus isOpaque = false is what lets the glass and
//    blur materials sample the desktop behind the window. With an opaque
//    window the material samples the window itself and you get a flat slab.
//
// The pane is interactive only while SpeakEasy is the frontmost app. Switch to
// anything else and it becomes click-through, so there is no mode to leave.

import AppKit

// MARK: - Window

final class PaneWindow: NSWindow {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 640, height: 170),
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        sharingType = .none
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .stationary,
                              .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }

    // Never takes focus, so clicking it can never interrupt a demo.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Page indicator

/// Dots for a handful of pages, a count once there are too many for dots.
final class PageDotsView: NSView {
    var total = 1 { didSet { needsDisplay = true } }
    var current = 0 { didSet { needsDisplay = true } }
    var color: NSColor = .white { didSet { needsDisplay = true } }

    private let maxDots = 12
    private let dot: CGFloat = 5
    private let gap: CGFloat = 5

    var usesDots: Bool { total <= maxDots }

    var intrinsicWidth: CGFloat {
        usesDots
            ? CGFloat(total) * dot + CGFloat(max(total - 1, 0)) * gap
            : 52
    }

    override func draw(_ dirtyRect: NSRect) {
        guard total > 0 else { return }

        if !usesDots {
            let text = Renderer.line(
                "\(current + 1)/\(total)",
                font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                color: color.withAlphaComponent(0.65),
                shadow: false,
                alignment: .right)
            let h = text.size().height
            text.draw(in: NSRect(x: 0, y: (bounds.height - h) / 2,
                                 width: bounds.width, height: h))
            return
        }

        let y = (bounds.height - dot) / 2
        var x = bounds.width - intrinsicWidth
        for i in 0..<total {
            let r = NSRect(x: x, y: y, width: dot, height: dot)
            let path = NSBezierPath(ovalIn: r)
            if i == current {
                color.withAlphaComponent(0.95).setFill()
                path.fill()
            } else {
                color.withAlphaComponent(0.32).setFill()
                path.fill()
            }
            x += dot + gap
        }
    }
}

// MARK: - Resize grip

/// Bottom-left-anchored window, so dragging this corner grows the pane right
/// and upward, which is what you want for something parked near the bottom.
final class PaneGrip: NSView {
    var minSize = NSSize(width: 240, height: 80)
    var onResized: (() -> Void)?

    private var lastMouse: NSPoint = .zero

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        NSColor(srgbRed: 0.50, green: 0.70, blue: 1, alpha: 0.80).setStroke()
        let line = NSBezierPath()
        line.lineWidth = 1.5
        line.lineCapStyle = .round
        for offset in [CGFloat(0), 5, 10] {
            line.move(to: NSPoint(x: r.minX + offset, y: r.maxY))
            line.line(to: NSPoint(x: r.maxX, y: r.minY + offset))
        }
        line.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        lastMouse = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - lastMouse.x
        let dy = now.y - lastMouse.y
        lastMouse = now

        var f = w.frame
        f.size.width = max(minSize.width, f.width + dx)
        f.size.height = max(minSize.height, f.height + dy)
        w.setFrame(f, display: true)
        onResized?()
    }

    override func mouseUp(with event: NSEvent) {
        onResized?()
    }
}

// MARK: - Pane outline shape

/// The pane's silhouette: a rounded rectangle, optionally with a bite taken
/// out of the top edge for the camera housing so the notch shows through.
struct PaneShape {
    var size: NSSize
    var radius: CGFloat
    /// Notch cut-out in pane-local coordinates, flush with the top edge.
    var notch: NSRect?

    func path() -> CGPath {
        let rect = NSRect(origin: .zero, size: size)
        guard let notch, notch.width > 1, notch.height > 1 else {
            return CGPath(roundedRect: rect, cornerWidth: radius,
                          cornerHeight: radius, transform: nil)
        }

        let x0 = rect.minX
        let y0 = rect.minY
        let x1 = rect.maxX
        let y1 = rect.maxY
        let radius = min(radius, min(size.width, size.height) / 2)
        let inner = min(10, notch.height / 2, notch.width / 2)
        let path = CGMutablePath()

        path.move(to: CGPoint(x: x0, y: y0 + radius))
        path.addQuadCurve(to: CGPoint(x: x0 + radius, y: y0),
                          control: CGPoint(x: x0, y: y0))
        path.addLine(to: CGPoint(x: x1 - radius, y: y0))
        path.addQuadCurve(to: CGPoint(x: x1, y: y0 + radius),
                          control: CGPoint(x: x1, y: y0))
        path.addLine(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: notch.maxX + inner, y: y1))
        path.addQuadCurve(to: CGPoint(x: notch.maxX, y: y1 - inner),
                          control: CGPoint(x: notch.maxX, y: y1))
        path.addLine(to: CGPoint(x: notch.maxX, y: notch.minY + inner))
        path.addQuadCurve(to: CGPoint(x: notch.maxX - inner, y: notch.minY),
                          control: CGPoint(x: notch.maxX, y: notch.minY))
        path.addLine(to: CGPoint(x: notch.minX + inner, y: notch.minY))
        path.addQuadCurve(to: CGPoint(x: notch.minX, y: notch.minY + inner),
                          control: CGPoint(x: notch.minX, y: notch.minY))
        path.addLine(to: CGPoint(x: notch.minX, y: y1 - inner))
        path.addQuadCurve(to: CGPoint(x: notch.minX - inner, y: y1),
                          control: CGPoint(x: notch.minX, y: y1))
        path.addLine(to: CGPoint(x: x0, y: y1))
        path.addLine(to: CGPoint(x: x0, y: y0 + radius))
        path.closeSubpath()
        return path
    }
}

/// Draws the hairline edge and, while the pane is grabbable, a dashed outline.
/// Both follow the notch cut-out, which a layer border could not.
///
/// Strokes through CGContext rather than NSBezierPath: NSBezierPath(cgPath:)
/// only exists on macOS 14 and up.
final class PaneEdgeView: NSView {
    var shape = PaneShape(size: .zero, radius: 18, notch: nil) {
        didSet { needsDisplay = true }
    }
    var hairline: NSColor? { didSet { needsDisplay = true } }
    var showsGrabOutline = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = shape.path()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(3)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.09).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()

        if let hairline {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(hairline.cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()
            ctx.restoreGState()
        }

        if showsGrabOutline {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor(srgbRed: 0.36, green: 0.58, blue: 1, alpha: 0.95).cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

// MARK: - Controller

final class PaneController: NSObject, NSWindowDelegate {
    let window = PaneWindow()

    private let store: NotesStore

    /// Background material, rebuilt when the mode changes.
    private var backgroundView: NSView?
    private let content = NSView()

    private let headingLabel = NSTextField(labelWithString: "")
    private let dots = PageDotsView()
    private let bodyClip = NSView()
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let peekLabel = NSTextField(labelWithString: "")
    private let scrollHint = NSTextField(labelWithString: "")

    /// Everything visual lives inside this, so one layer mask gives the whole
    /// pane its silhouette including the notch bite.
    private let shapeHost = NSView()
    private let shapeMask = CAShapeLayer()
    private let edge = PaneEdgeView()
    private let grip = PaneGrip()

    private var builtBackground: PaneBackground?
    private var isApplyingFrame = false

    /// True while SpeakEasy is frontmost, which is when the pane is grabbable.
    private(set) var isGrabbable = false

    var onFrameChange: (() -> Void)?
    var onVisibilityChange: (() -> Void)?
    var onAutoScrollChange: (() -> Void)?

    // Scrolling within the current page
    private var scrollOffset: CGFloat = 0
    private var maxScroll: CGFloat = 0
    private var lineHeight: CGFloat = 20
    private var renderedPageKey = ""

    /// Cached during layout so scrolling can move the text without redoing the
    /// auto-fit measurement, which matters at 30 frames a second.
    private var bodyAvailable: CGFloat = 0
    private var bodyContentH: CGFloat = 0
    private var hintFont = NSFont.systemFont(ofSize: 10)
    private var hintColor = NSColor.white
    private var hintShadow = false

    private var autoScrollTimer: Timer?
    private(set) var isAutoScrolling = false

    var canScroll: Bool { maxScroll > 0.5 }

    init(store: NotesStore) {
        self.store = store
        super.init()

        for label in [headingLabel, bodyLabel, peekLabel, scrollHint] {
            label.isBezeled = false
            label.drawsBackground = false
            label.isEditable = false
            label.isSelectable = false
        }
        headingLabel.lineBreakMode = .byClipping
        peekLabel.lineBreakMode = .byTruncatingTail

        bodyClip.wantsLayer = true
        bodyClip.layer?.masksToBounds = true
        bodyClip.addSubview(bodyLabel)

        // Glass positions its contentView itself; this keeps the other two
        // background modes in step without relying on the render pass alone.
        content.autoresizingMask = [.width, .height]
        content.addSubview(headingLabel)
        content.addSubview(dots)
        content.addSubview(bodyClip)
        content.addSubview(peekLabel)
        content.addSubview(scrollHint)

        shapeHost.wantsLayer = true
        shapeMask.fillRule = .evenOdd
        shapeHost.layer?.mask = shapeMask

        let host = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = host

        grip.isHidden = true
        grip.onResized = { [weak self] in
            guard let self else { return }
            self.saveFrame()
            self.layoutAndRender()
            self.onFrameChange?()
        }

        window.delegate = self

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged),
                       name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(appBecameActive),
                       name: NSApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appResignedActive),
                       name: NSApplication.didResignActiveNotification, object: nil)
    }

    // MARK: Glass and other backgrounds

    /// NSGlassEffectView implicitly animates layout changes, which fights our
    /// own frame maths, so all geometry work runs with implicit animation off.
    private func withoutAnimation(_ work: () -> Void) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        work()
        NSAnimationContext.endGrouping()
    }

    private func rebuildBackgroundIfNeeded(_ theme: Theme) {
        let mode = theme.background.effective
        guard mode != builtBackground else { return }
        builtBackground = mode

        backgroundView?.removeFromSuperview()
        content.removeFromSuperview()

        guard let host = window.contentView else { return }

        let container: NSView
        switch mode {
        case .glass:
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                // Content must go in contentView; arbitrary subviews are not
                // guaranteed to sit inside the glass.
                glass.contentView = content
                container = glass
            } else {
                container = PaneController.blurView()
                container.addSubview(content)
            }
        case .blur:
            container = PaneController.blurView()
            container.addSubview(content)
        case .tint:
            // Just a translucent layer. No material, so nothing behind the
            // pane is blurred or dimmed beyond the fill itself.
            let v = NSView()
            v.wantsLayer = true
            container = v
            container.addSubview(content)
        }

        shapeHost.addSubview(container)
        host.addSubview(shapeHost)
        // Edge and grip sit above the material, and outside the mask so the
        // hairline is not clipped in half by its own silhouette.
        host.addSubview(edge)
        host.addSubview(grip)
        backgroundView = container
    }

    private static func blurView() -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        // Behind-window is what samples the desktop and other apps.
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        return v
    }

    /// Corner rounding and the notch bite come from the shapeHost mask, so the
    /// background views deliberately do no shaping of their own.
    private func styleBackground(_ theme: Theme) {
        guard let bg = backgroundView else { return }
        shapeHost.layer?.shadowOpacity = 0
        switch theme.background.effective {
        case .glass:
            if #available(macOS 26.0, *), let glass = bg as? NSGlassEffectView {
                glass.cornerRadius = 0
                glass.tintColor = theme.tint.alphaComponent > 0.01 ? theme.tint : nil
            }
        case .blur:
            applyTintOverlay(theme)
        case .tint:
            bg.layer?.backgroundColor = theme.tint.cgColor
        }
    }

    /// The faint light edge real Mac panels have. Keyed off the fill's
    /// brightness so it reads correctly on a light tint too.
    private func hairlineColor(_ theme: Theme) -> NSColor? {
        guard theme.hairline else { return nil }
        return Contrast.luminance(theme.tint) > 0.35
            ? NSColor.black.withAlphaComponent(0.16)
            : NSColor.white.withAlphaComponent(0.18)
    }

    /// Blur mode gets its tint from a coloured layer under the content.
    private var tintOverlay: NSView?

    private func applyTintOverlay(_ theme: Theme) {
        guard let bg = backgroundView else { return }
        if tintOverlay?.superview !== bg {
            tintOverlay?.removeFromSuperview()
            let v = NSView()
            v.wantsLayer = true
            bg.addSubview(v, positioned: .below, relativeTo: content)
            tintOverlay = v
        }
        tintOverlay?.frame = bg.bounds
        tintOverlay?.layer?.cornerRadius = theme.corner
        tintOverlay?.layer?.masksToBounds = true
        tintOverlay?.layer?.backgroundColor = theme.tint.cgColor
    }

    // MARK: Frame

    static var mainScreen: NSScreen? {
        NSScreen.main ?? NSScreen.screens.first
    }

    static var screenFrame: NSRect {
        mainScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// The camera housing, in screen coordinates, or nil on a display without
    /// one. Derived from the safe area and the two areas beside the housing,
    /// so there is nothing model-specific hardcoded.
    static func notchRect(on screen: NSScreen) -> NSRect? {
        let inset = screen.safeAreaInsets.top
        guard inset > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX else { return nil }
        let f = screen.frame
        return NSRect(x: left.maxX, y: f.maxY - inset,
                      width: right.minX - left.maxX, height: inset)
    }

    static var hasNotch: Bool {
        guard let screen = mainScreen else { return false }
        return notchRect(on: screen) != nil
    }

    // MARK: Position

    var position: PanePosition {
        get {
            PanePosition(rawValue: UserDefaults.standard.integer(forKey: PrefKey.panePosition))
                ?? (PaneController.hasNotch ? .underCamera : .bottom)
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: PrefKey.panePosition)
        }
    }

    func setPosition(_ p: PanePosition) {
        position = p
        applyFrame()
        layoutAndRender()
        onFrameChange?()
    }

    func bottomFrame() -> NSRect {
        let f = PaneController.screenFrame
        let w = min(920, f.width * 0.66)
        return NSRect(x: f.midX - w / 2, y: f.minY + 40, width: w, height: 170)
    }

    /// Hugging the notch: the pane rises to the very top of the screen either
    /// side of the camera housing. On a display without one it tucks just under
    /// the menu bar instead, which is the same idea near the same eye-line.
    func underCameraFrame() -> NSRect {
        guard let screen = PaneController.mainScreen else { return bottomFrame() }
        let f = screen.frame
        let bodyHeight: CGFloat = 150

        if let notch = PaneController.notchRect(on: screen) {
            let width = min(max(notch.width + 440, 560), f.width * 0.62)
            let height = bodyHeight + notch.height
            return NSRect(x: notch.midX - width / 2,
                          y: f.maxY - height,
                          width: width, height: height)
        }

        let visible = screen.visibleFrame
        let width = min(max(f.width * 0.42, 560), 820)
        return NSRect(x: f.midX - width / 2,
                      y: visible.maxY - bodyHeight - 8,
                      width: width, height: bodyHeight)
    }

    func savedFrame() -> NSRect {
        let d = UserDefaults.standard
        guard d.bool(forKey: PrefKey.hasCustomFrame) else { return bottomFrame() }
        return NSRect(x: d.double(forKey: PrefKey.frameX),
                      y: d.double(forKey: PrefKey.frameY),
                      width: d.double(forKey: PrefKey.frameW),
                      height: d.double(forKey: PrefKey.frameH))
    }

    func loadFrame() -> NSRect {
        switch position {
        case .underCamera: return clamped(underCameraFrame())
        case .bottom:      return clamped(bottomFrame())
        case .custom:      return clamped(savedFrame())
        }
    }

    /// The notch bite in pane-local coordinates, if the pane is actually tucked
    /// against the top of a screen that has a camera housing.
    private func localNotch(for frame: NSRect) -> NSRect? {
        guard let screen = PaneController.mainScreen,
              let notch = PaneController.notchRect(on: screen) else { return nil }
        // Only bite when the pane really reaches the top edge.
        guard abs(frame.maxY - screen.frame.maxY) < 2 else { return nil }
        let x = notch.minX - frame.minX
        guard x > 4, x + notch.width < frame.width - 4 else { return nil }
        return NSRect(x: x, y: frame.height - notch.height,
                      width: notch.width, height: notch.height)
    }

    func clamped(_ rect: NSRect) -> NSRect {
        var r = rect
        let s = PaneController.screenFrame
        r.size.width = min(max(r.width, 240), s.width)
        r.size.height = min(max(r.height, 80), s.height)
        r.origin.x = min(max(r.minX, s.minX), s.maxX - r.width)
        r.origin.y = min(max(r.minY, s.minY), s.maxY - r.height)
        return r
    }

    func applyFrame() {
        withoutAnimation {
            isApplyingFrame = true
            window.setFrame(loadFrame(), display: true)
            isApplyingFrame = false
        }
    }

    func setFrameAndSave(_ rect: NSRect) {
        withoutAnimation {
            isApplyingFrame = true
            window.setFrame(clamped(rect), display: true)
            isApplyingFrame = false
        }
        saveFrame()
        layoutAndRender()
        onFrameChange?()
    }

    /// Moving or resizing the pane by hand makes the position Custom. Without
    /// this, the next reposition would snap your pane back and feel broken.
    func saveFrame() {
        let d = UserDefaults.standard
        let f = window.frame
        d.set(Double(f.origin.x), forKey: PrefKey.frameX)
        d.set(Double(f.origin.y), forKey: PrefKey.frameY)
        d.set(Double(f.width), forKey: PrefKey.frameW)
        d.set(Double(f.height), forKey: PrefKey.frameH)
        d.set(true, forKey: PrefKey.hasCustomFrame)
        position = .custom
    }

    func resetFrame() {
        UserDefaults.standard.set(false, forKey: PrefKey.hasCustomFrame)
        position = PaneController.hasNotch ? .underCamera : .bottom
        applyFrame()
        layoutAndRender()
        onFrameChange?()
    }

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame else { return }
        saveFrame()
        onFrameChange?()
    }

    func windowDidResize(_ notification: Notification) {
        guard !isApplyingFrame else { return }
        layoutAndRender()
    }

    @objc private func screensChanged() {
        applyFrame()
        layoutAndRender()
    }

    // MARK: Grabbable state

    @objc private func appBecameActive() {
        setGrabbable(true)
    }

    @objc private func appResignedActive() {
        setGrabbable(false)
    }

    private func setGrabbable(_ on: Bool) {
        isGrabbable = on
        window.ignoresMouseEvents = !on
        window.isMovableByWindowBackground = on
        edge.showsGrabOutline = on
        grip.isHidden = !on
        layoutAndRender()
    }

    // MARK: Scrolling

    func scrollBy(_ direction: Int) {
        // Taking manual control stops the automatic scroll.
        stopAutoScroll()
        guard canScroll else { return }
        let lines = max(1, CGFloat(UserDefaults.standard.double(forKey: PrefKey.scrollLines)))
        let next = min(max(scrollOffset + lineHeight * lines * CGFloat(direction), 0), maxScroll)
        guard abs(next - scrollOffset) > 0.01 else { return }
        scrollOffset = next
        applyScrollOffset()
    }

    /// Cheap path: reposition the text and restate the indicator, no remeasuring.
    private func applyScrollOffset() {
        withoutAnimation {
            var f = bodyLabel.frame
            f.origin.y = bodyAvailable - bodyContentH + scrollOffset
            bodyLabel.frame = f
            scrollHint.attributedStringValue = Renderer.line(
                scrollGlyph(), font: hintFont,
                color: hintColor, shadow: hintShadow, alignment: .right)
        }
    }

    // MARK: Auto-scroll

    func toggleAutoScroll() {
        isAutoScrolling ? stopAutoScroll() : startAutoScroll()
    }

    func startAutoScroll() {
        guard !isAutoScrolling else { return }
        if !isVisible { show() }
        guard canScroll else { return }
        // Already at the end: start over rather than doing nothing visible.
        if scrollOffset >= maxScroll - 0.5 { scrollOffset = 0 }

        isAutoScrolling = true
        let tick = 1.0 / 30.0
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: tick,
                                              repeats: true) { [weak self] _ in
            self?.advanceAutoScroll(by: tick)
        }
        applyScrollOffset()
        onAutoScrollChange?()
    }

    func stopAutoScroll() {
        guard isAutoScrolling else { return }
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        isAutoScrolling = false
        applyScrollOffset()
        onAutoScrollChange?()
    }

    private func advanceAutoScroll(by seconds: Double) {
        let speed = max(4, UserDefaults.standard.double(forKey: PrefKey.autoScrollSpeed))
        let next = scrollOffset + CGFloat(speed * seconds)
        if next >= maxScroll {
            scrollOffset = maxScroll
            stopAutoScroll()
            return
        }
        scrollOffset = next
        applyScrollOffset()
    }

    // MARK: Rendering

    private func fittedHeadingSize(_ text: String, base: CGFloat, maxWidth: CGFloat,
                                   theme: Theme) -> CGFloat {
        guard !text.isEmpty, maxWidth > 1 else { return base }
        let floor = min(8, base)
        var candidate = base
        while candidate > floor {
            let width = (text as NSString).size(withAttributes: [.font: theme.headingFont(size: candidate)]).width
            if width <= maxWidth { break }
            candidate -= 0.5
        }
        return max(floor, candidate)
    }

    func layoutAndRender() {
        guard let host = window.contentView else { return }
        var theme = Theme.load()
        theme.heading = .white
        theme.text = .white
        theme.useShadow = false

        rebuildBackgroundIfNeeded(theme)

        withoutAnimation {
            let bounds = host.bounds
            window.alphaValue = theme.opacity

            shapeHost.frame = bounds
            backgroundView?.frame = bounds
            content.frame = bounds
            styleBackground(theme)

            // Silhouette: rounded rect, with a bite for the camera housing when
            // the pane is tucked against the top of a notched screen.
            let notch = localNotch(for: window.frame)
            let shape = PaneShape(size: bounds.size, radius: theme.corner, notch: notch)
            shapeMask.frame = bounds
            shapeMask.path = shape.path()

            edge.frame = bounds
            edge.shape = shape
            edge.hairline = hairlineColor(theme)

            let page = store.current
            let title = page?.title ?? ""
            let text = page?.body ?? ""

            // Moving to another page starts you at the top of it.
            let key = "p\(store.index)"
            if key != renderedPageKey {
                renderedPageKey = key
                scrollOffset = 0
                // Changing page cancels an automatic scroll: it belongs to the
                // page you started it on.
                if isAutoScrolling {
                    autoScrollTimer?.invalidate()
                    autoScrollTimer = nil
                    isAutoScrolling = false
                    DispatchQueue.main.async { [weak self] in self?.onAutoScrollChange?() }
                }
            }

            let pad = theme.padding
            let innerW = max(40, bounds.width - pad * 2)
            let notchInset = notch?.height ?? 0

            // With a notch, the strips either side of the camera housing are
            // dead space, so the heading goes in the left one and the page dots
            // in the right one. The body then gets the full width below, and
            // gains back the vertical room a separate header row would cost.
            let flanks = notch != nil
                && (notch!.minX - pad) > 90
                && (bounds.width - pad - notch!.maxX) > 60

            // Peek row along the bottom edge.
            let peekFont = theme.bodyFont(size: max(9, theme.fontSize * 0.62))
            let hasPeek = store.upcoming != nil || store.pages.count > 1
            let peekH = hasPeek ? ceil(peekFont.ascender - peekFont.descender) + 4 : 0
            let peekGap: CGFloat = hasPeek ? 6 : 0

            dots.total = store.pages.count
            dots.current = store.index
            dots.color = theme.text
            let dotsW = dots.intrinsicWidth
            let dotsH: CGFloat = 12
            let headingMaxWidth = flanks
                ? max(10, (notch?.minX ?? pad) - pad - 10)
                : max(10, innerW - dotsW - 12)

            // Auto-fit: step the size down until the body fits what is left
            // after the heading and the peek row, recomputing each time since
            // the heading scales with the body.
            let floorSize = min(theme.minFontSize, theme.fontSize)
            var size = theme.fontSize
            var headerH: CGFloat = 0
            var attr = NSAttributedString()
            var fits = false

            while true {
                let headingSize = fittedHeadingSize(title, base: size + 2,
                                                     maxWidth: headingMaxWidth, theme: theme)
                let headFont = theme.headingFont(size: headingSize)
                // In flank mode the heading lives beside the notch, so it costs
                // no vertical space at all.
                headerH = (flanks || title.isEmpty)
                    ? 0 : ceil(headFont.ascender - headFont.descender) + 5
                let gap: CGFloat = headerH > 0 ? 4 : 0
                let topPad: CGFloat = flanks ? 4 : pad
                let avail = bounds.height - notchInset - topPad - pad
                    - headerH - gap - peekH - peekGap

                attr = Renderer.body(text, size: size, theme: theme)
                let measured = attr.boundingRect(
                    with: NSSize(width: innerW, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading])
                fits = ceil(measured.height) <= avail

                if fits || !theme.autoFit || size <= floorSize { break }
                size -= 0.5
            }

            headingLabel.isHidden = title.isEmpty
            let bodyTop: CGFloat

            if flanks, let notch {
                // Heading in the left flank, dots in the right flank, both
                // vertically centred on the notch row.
                let rowY = bounds.height - notchInset
                let flankSize = fittedHeadingSize(
                    title, base: min(size + 1, max(11, notchInset - 14)),
                    maxWidth: max(10, notch.minX - pad - 10), theme: theme)
                let flankFont = theme.headingFont(size: flankSize)
                let flankH = ceil(flankFont.ascender - flankFont.descender)

                headingLabel.attributedStringValue = Renderer.line(
                    title, font: flankFont, color: theme.heading,
                    shadow: theme.useShadow)
                headingLabel.frame = NSRect(
                    x: pad, y: rowY + (notchInset - flankH) / 2,
                    width: max(10, notch.minX - pad - 10), height: flankH)

                let rightEdge = bounds.width - pad
                let rightStart = notch.maxX + 10
                dots.frame = NSRect(
                    x: max(rightStart, rightEdge - dotsW),
                    y: rowY + (notchInset - dotsH) / 2,
                    width: min(dotsW, rightEdge - rightStart), height: dotsH)

                bodyTop = rowY - 4
            } else {
                let topY = bounds.height - pad - notchInset
                let headerRowH = max(headerH, dotsH)
                let headerY = topY - headerRowH

                headingLabel.attributedStringValue = Renderer.line(
                    title,
                    font: theme.headingFont(size: fittedHeadingSize(
                        title, base: size + 2, maxWidth: headingMaxWidth, theme: theme)),
                    color: theme.heading,
                    shadow: theme.useShadow)
                headingLabel.frame = NSRect(x: pad, y: headerY,
                                            width: max(10, innerW - dotsW - 12),
                                            height: headerRowH)

                dots.frame = NSRect(x: bounds.width - pad - dotsW,
                                    y: headerY + (headerRowH - dotsH) / 2,
                                    width: dotsW, height: dotsH)

                bodyTop = title.isEmpty ? topY : headerY - 4
            }

            // Body, clipped so overflow can scroll rather than spill.
            let bodyBottom = pad + peekH + peekGap
            let available = max(10, bodyTop - bodyBottom)

            let measured = attr.boundingRect(
                with: NSSize(width: innerW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            let contentH = ceil(measured.height) + 2

            maxScroll = max(0, contentH - available)
            scrollOffset = min(max(scrollOffset, 0), maxScroll)
            lineHeight = max(8, size * (1 + theme.lineSpacing))
            bodyAvailable = available
            bodyContentH = contentH

            bodyLabel.attributedStringValue = attr
            bodyClip.frame = NSRect(x: pad, y: bodyBottom, width: innerW, height: available)
            bodyLabel.frame = NSRect(x: 0, y: available - contentH + scrollOffset,
                                     width: innerW, height: contentH)

            // Peek row: what is coming next, plus a scroll affordance.
            peekLabel.isHidden = !hasPeek
            scrollHint.isHidden = !hasPeek
            if hasPeek {
                let peekText: String
                if let up = store.upcoming {
                    peekText = "Next  \u{2192}  " + up.displayTitle
                } else {
                    peekText = "Last page"
                }
                peekLabel.attributedStringValue = Renderer.line(
                    peekText, font: peekFont,
                    color: .white,
                    shadow: theme.useShadow)

                hintFont = peekFont
                hintColor = .white
                hintShadow = theme.useShadow

                let hintText = scrollGlyph()
                scrollHint.attributedStringValue = Renderer.line(
                    hintText, font: hintFont, color: hintColor,
                    shadow: hintShadow, alignment: .right)

                let hintW: CGFloat = hintText.isEmpty ? 0 : 22
                peekLabel.frame = NSRect(x: pad, y: pad,
                                         width: max(10, innerW - hintW - 6), height: peekH)
                scrollHint.frame = NSRect(x: bounds.width - pad - hintW, y: pad,
                                          width: hintW, height: peekH)
            }

            // Grab affordance.
            let gripSize: CGFloat = 20
            grip.frame = NSRect(x: bounds.maxX - gripSize - 4,
                                y: bounds.maxY - gripSize - 4,
                                width: gripSize, height: gripSize)
            window.invalidateCursorRects(for: grip)
        }
    }

    private func scrollGlyph() -> String {
        if isAutoScrolling { return "\u{25B6}" }
        guard canScroll else { return "" }
        let more = scrollOffset < maxScroll - 0.5
        let less = scrollOffset > 0.5
        switch (less, more) {
        case (true, true):   return "\u{2195}"
        case (false, true):  return "\u{25BE}"
        case (true, false):  return "\u{25B4}"
        case (false, false): return ""
        }
    }

    // MARK: Visibility

    var isVisible: Bool { window.isVisible }

    func show() {
        if !window.isVisible { applyFrame() }
        layoutAndRender()
        window.orderFrontRegardless()
        UserDefaults.standard.set(true, forKey: PrefKey.paneVisible)
        onVisibilityChange?()
    }

    func hide() {
        stopAutoScroll()
        window.orderOut(nil)
        UserDefaults.standard.set(false, forKey: PrefKey.paneVisible)
        onVisibilityChange?()
    }

    func toggle() { isVisible ? hide() : show() }
}
