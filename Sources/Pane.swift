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
        NSColor.white.withAlphaComponent(0.85).setStroke()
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

/// Dashed outline shown while the pane is grabbable.
final class PaneOutlineView: NSView {
    var radius: CGFloat = 18 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                xRadius: radius, yRadius: radius)
        path.lineWidth = 2
        let dash: [CGFloat] = [6, 4]
        path.setLineDash(dash, count: dash.count, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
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

    private let outline = PaneOutlineView()
    private let grip = PaneGrip()

    private var builtBackground: PaneBackground?
    private var isApplyingFrame = false

    /// True while SpeakEasy is frontmost, which is when the pane is grabbable.
    private(set) var isGrabbable = false

    var onFrameChange: (() -> Void)?
    var onVisibilityChange: (() -> Void)?

    // Scrolling within the current page
    private var scrollOffset: CGFloat = 0
    private var maxScroll: CGFloat = 0
    private var lineHeight: CGFloat = 20
    private var renderedPageKey = ""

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
        headingLabel.lineBreakMode = .byTruncatingTail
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

        let host = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = host

        outline.isHidden = true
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
        case .solid:
            let v = NSView()
            v.wantsLayer = true
            container = v
            container.addSubview(content)
        }

        host.addSubview(container)
        // Outline and grip sit above the material, not inside it.
        host.addSubview(outline)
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

    private func styleBackground(_ theme: Theme) {
        guard let bg = backgroundView else { return }
        let mode = theme.background.effective
        let radius = theme.corner

        switch mode {
        case .glass:
            if #available(macOS 26.0, *), let glass = bg as? NSGlassEffectView {
                glass.cornerRadius = radius
                glass.tintColor = theme.tint.alphaComponent > 0.01 ? theme.tint : nil
            }
        case .blur:
            if let effect = bg as? NSVisualEffectView {
                effect.wantsLayer = true
                effect.layer?.cornerRadius = radius
                effect.layer?.masksToBounds = true
                effect.maskImage = nil
            }
            applyTintOverlay(theme)
        case .solid:
            bg.layer?.cornerRadius = radius
            bg.layer?.masksToBounds = true
            bg.layer?.backgroundColor = theme.tint.cgColor
        }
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

    static var screenFrame: NSRect {
        (NSScreen.main ?? NSScreen.screens.first)?.frame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    func defaultFrame() -> NSRect {
        let f = PaneController.screenFrame
        let w = min(920, f.width * 0.66)
        return NSRect(x: f.midX - w / 2, y: f.minY + 40, width: w, height: 170)
    }

    func loadFrame() -> NSRect {
        let d = UserDefaults.standard
        guard d.bool(forKey: PrefKey.hasCustomFrame) else { return defaultFrame() }
        return clamped(NSRect(x: d.double(forKey: PrefKey.frameX),
                              y: d.double(forKey: PrefKey.frameY),
                              width: d.double(forKey: PrefKey.frameW),
                              height: d.double(forKey: PrefKey.frameH)))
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

    func saveFrame() {
        let d = UserDefaults.standard
        let f = window.frame
        d.set(Double(f.origin.x), forKey: PrefKey.frameX)
        d.set(Double(f.origin.y), forKey: PrefKey.frameY)
        d.set(Double(f.width), forKey: PrefKey.frameW)
        d.set(Double(f.height), forKey: PrefKey.frameH)
        d.set(true, forKey: PrefKey.hasCustomFrame)
    }

    func resetFrame() {
        UserDefaults.standard.set(false, forKey: PrefKey.hasCustomFrame)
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
        outline.isHidden = !on
        grip.isHidden = !on
        layoutAndRender()
    }

    // MARK: Scrolling

    func scrollBy(_ direction: Int) {
        guard canScroll else { return }
        let lines = max(1, CGFloat(UserDefaults.standard.double(forKey: PrefKey.scrollLines)))
        let next = min(max(scrollOffset + lineHeight * lines * CGFloat(direction), 0), maxScroll)
        guard abs(next - scrollOffset) > 0.01 else { return }
        scrollOffset = next
        layoutAndRender()
    }

    // MARK: Rendering

    func layoutAndRender() {
        guard let host = window.contentView else { return }
        let theme = Theme.load()

        rebuildBackgroundIfNeeded(theme)

        withoutAnimation {
            let bounds = host.bounds
            window.alphaValue = theme.opacity

            backgroundView?.frame = bounds
            outline.frame = bounds
            outline.radius = theme.corner
            content.frame = bounds
            styleBackground(theme)

            let page = store.current
            let title = page?.title ?? ""
            let text = page?.body ?? ""

            // Moving to another page starts you at the top of it.
            let key = "p\(store.index)"
            if key != renderedPageKey {
                renderedPageKey = key
                scrollOffset = 0
            }

            let pad = theme.padding
            let innerW = max(40, bounds.width - pad * 2)

            // Peek row along the bottom edge.
            let peekFont = theme.bodyFont(size: max(9, theme.fontSize * 0.62))
            let hasPeek = store.upcoming != nil || store.pages.count > 1
            let peekH = hasPeek ? ceil(peekFont.ascender - peekFont.descender) + 4 : 0
            let peekGap: CGFloat = hasPeek ? 6 : 0

            // Auto-fit: step the size down until the body fits what is left
            // after the heading and the peek row, recomputing each time since
            // the heading scales with the body.
            let floorSize = min(theme.minFontSize, theme.fontSize)
            var size = theme.fontSize
            var headerH: CGFloat = 0
            var attr = NSAttributedString()
            var fits = false

            while true {
                let headFont = theme.headingFont(size: size + 2)
                headerH = title.isEmpty ? 0 : ceil(headFont.ascender - headFont.descender) + 5
                let gap: CGFloat = headerH > 0 ? 4 : 0
                let avail = bounds.height - pad * 2 - headerH - gap - peekH - peekGap

                attr = Renderer.body(text, size: size, theme: theme)
                let measured = attr.boundingRect(
                    with: NSSize(width: innerW, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading])
                fits = ceil(measured.height) <= avail

                if fits || !theme.autoFit || size <= floorSize { break }
                size -= 0.5
            }

            // Heading and dots share the top row.
            dots.total = store.pages.count
            dots.current = store.index
            dots.color = theme.text
            let dotsW = dots.intrinsicWidth
            let dotsH: CGFloat = 12

            let topY = bounds.height - pad
            let headerY = topY - max(headerH, dotsH)
            let headerRowH = max(headerH, dotsH)

            headingLabel.isHidden = title.isEmpty
            headingLabel.attributedStringValue = Renderer.line(
                title,
                font: theme.headingFont(size: size + 2),
                color: theme.heading,
                shadow: theme.useShadow)
            headingLabel.frame = NSRect(x: pad, y: headerY,
                                        width: max(10, innerW - dotsW - 12),
                                        height: headerRowH)

            dots.frame = NSRect(x: bounds.width - pad - dotsW,
                                y: headerY + (headerRowH - dotsH) / 2,
                                width: dotsW, height: dotsH)

            // Body, clipped so overflow can scroll rather than spill.
            let bodyTop = title.isEmpty ? topY : headerY - 4
            let bodyBottom = pad + peekH + peekGap
            let available = max(10, bodyTop - bodyBottom)

            let measured = attr.boundingRect(
                with: NSSize(width: innerW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            let contentH = ceil(measured.height) + 2

            maxScroll = max(0, contentH - available)
            scrollOffset = min(max(scrollOffset, 0), maxScroll)
            lineHeight = max(8, size * (1 + theme.lineSpacing))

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
                    color: theme.text.withAlphaComponent(0.45),
                    shadow: theme.useShadow)

                let hintText = scrollGlyph()
                scrollHint.attributedStringValue = Renderer.line(
                    hintText, font: peekFont,
                    color: theme.text.withAlphaComponent(0.55),
                    shadow: theme.useShadow,
                    alignment: .right)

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
        window.orderOut(nil)
        UserDefaults.standard.set(false, forKey: PrefKey.paneVisible)
        onVisibilityChange?()
    }

    func toggle() { isVisible ? hide() : show() }
}
