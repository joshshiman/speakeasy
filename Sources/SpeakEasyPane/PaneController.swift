import AppKit
import SpeakEasyLayout
import SpeakEasyModel
import SpeakEasyRender

/// The pane facts the caller needs, mirrored from `SpeakEasyProtocol.PaneState`.
///
/// It is a separate type rather than an import because the pane target does not
/// depend on the protocol target (see `Package.swift`): the wire contract sits
/// above the pane, not below it. The helper maps one to the other in six lines.
public struct PaneStatus: Equatable {
    public var visible: Bool
    public var position: SnapPosition
    public var canScroll: Bool
    public var autoScrolling: Bool
    /// True while the handles are showing. There is no "adjust mode" any more;
    /// the handles are the affordance.
    public var adjusting: Bool
    public var hasNotch: Bool

    public init(
        visible: Bool = false,
        position: SnapPosition = .underCamera,
        canScroll: Bool = false,
        autoScrolling: Bool = false,
        adjusting: Bool = false,
        hasNotch: Bool = false
    ) {
        self.visible = visible
        self.position = position
        self.canScroll = canScroll
        self.autoScrolling = autoScrolling
        self.adjusting = adjusting
        self.hasNotch = hasNotch
    }
}

/// Owns the pane window, the glass, the two handle windows and the scroll.
///
/// Everything here is main-thread AppKit, and every entry point asserts it.
/// Frames are only ever produced by `PaneLayout.frame(for:screen:savedCustom:)`
/// through the screen this controller was given — never `NSScreen.main`.
public final class PaneController {

    // MARK: - Public state

    public let window: PaneWindow
    public var appearance: PaneAppearance
    public private(set) var position: SnapPosition
    public private(set) var isAutoScrolling = false

    /// Fired when the pane moved or resized.
    public var onFrameChange: (() -> Void)?
    /// Fired when anything in `paneState` that the editor would draw changes:
    /// visibility, position, scrollability, auto-scroll, handle visibility.
    public var onStateChange: (() -> Void)?

    public var currentFrame: CGRect {
        paneAssertMain("currentFrame")
        return window.frame
    }

    public var paneState: PaneStatus {
        paneAssertMain("paneState")
        return PaneStatus(
            visible: window.isVisible,
            position: position,
            canScroll: maxScroll > 0.5,
            autoScrolling: isAutoScrolling,
            adjusting: handlesVisible,
            hasNotch: metrics.hasNotch
        )
    }

    /// The display the pane lives on. Set at init, changed explicitly or when
    /// that display goes away; never re-derived from `NSScreen.main`.
    public private(set) var screen: NSScreen

    // MARK: - Private state

    private var savedCustom: CGRect?
    private var style = RenderStyle()
    private var card = Card()
    private var cardIndex = 0
    private var cardCount = 1

    private var rendered: RenderedCard?
    private var lastArrangement: PaneLayout.Arrangement?
    private var maxScroll: CGFloat = 0
    private var scrollOffset: CGFloat = 0
    private var lineHeight: CGFloat = 20

    private var handlesVisible = false
    private var dragging = false
    private var resizeStart: CGRect?
    private var moveStart: CGRect?
    private var ghostTarget: SnapPosition?
    private var hideWork: DispatchWorkItem?
    private var scrollTimer: Timer?
    private var autoTimer: Timer?
    private var screenObserver: NSObjectProtocol?

    // MARK: - Views

    private let host = PaneHostView()
    private let shapeHost = NSView()
    private let shapeMask = CAShapeLayer()
    private let glass = PaneGlassView()
    private let contentView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let dots = PaneDotsView()
    private let bodyView = PaneBodyView()
    private let edge = PaneEdgeView()

    private let resizeHandleWindow: PaneHandleWindow
    private let moveHandleWindow: PaneHandleWindow
    private let resizeHandleView = PaneHandleView(kind: .resize)
    private let moveHandleView = PaneHandleView(kind: .move)
    private let ghostWindow = PaneGhostWindow()
    private let ghostView = PaneGhostView()

    // MARK: - Init

    public init(
        screen: NSScreen? = nil,
        position: SnapPosition? = nil,
        appearance: PaneAppearance = PaneAppearance(),
        style: RenderStyle = RenderStyle()
    ) {
        paneAssertMain("PaneController.init")

        let resolved = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let display = resolved else {
            fatalError("SpeakEasyPane: no display to put the pane on")
        }

        self.window = PaneWindow()
        self.screen = display
        self.appearance = appearance
        self.style = style
        self.position = position
            ?? (ScreenMetrics(display).hasNotch ? .underCamera : .bottom)
        self.savedCustom = nil

        let resizeSize = PaneGeometry.resizeWindowSize
        self.resizeHandleWindow = PaneHandleWindow(size: resizeSize)
        self.moveHandleWindow = PaneHandleWindow(size: PaneGeometry.moveHandleSize)

        buildViewTree()
        wireHandles()
        observeScreenChanges()

        applyFrame()
        relayout()
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        scrollTimer?.invalidate()
        autoTimer?.invalidate()
    }

    private func buildViewTree() {
        host.frame = NSRect(origin: .zero, size: window.frame.size)
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        // Everything visual sits inside one masked host, so a single even-odd
        // mask gives the glass, the tint and the text the same silhouette —
        // rounded corners plus the notch bite — with no chance of the material
        // and the content disagreeing about the edge.
        shapeHost.frame = host.bounds
        shapeHost.autoresizingMask = [.width, .height]
        shapeHost.wantsLayer = true
        shapeMask.fillRule = .evenOdd
        shapeHost.layer?.mask = shapeMask
        host.addSubview(shapeHost)

        glass.frame = host.bounds
        glass.autoresizingMask = [.width, .height]
        shapeHost.addSubview(glass)

        contentView.frame = host.bounds
        contentView.autoresizingMask = [.width, .height]
        shapeHost.addSubview(contentView)

        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.usesSingleLineMode = true
        titleLabel.isHidden = true
        contentView.addSubview(titleLabel)

        contentView.addSubview(dots)
        contentView.addSubview(bodyView)

        // The hairline sits outside the mask so the stroke is not clipped in
        // half by the silhouette it traces.
        edge.frame = host.bounds
        edge.autoresizingMask = [.width, .height]
        host.addSubview(edge)

        resizeHandleView.frame = NSRect(origin: .zero, size: PaneGeometry.resizeWindowSize)
        resizeHandleView.autoresizingMask = [.width, .height]
        resizeHandleView.glyphInset = PaneGeometry.cursorMargin
        resizeHandleWindow.contentView = resizeHandleView

        moveHandleView.frame = NSRect(origin: .zero, size: PaneGeometry.moveHandleSize)
        moveHandleView.autoresizingMask = [.width, .height]
        moveHandleWindow.contentView = moveHandleView

        ghostWindow.contentView = ghostView
    }

    private func wireHandles() {
        resizeHandleView.onHover = { [weak self] inside in self?.handleHover(inside) }
        resizeHandleView.onDragBegin = { [weak self] in self?.beginResize() }
        resizeHandleView.onDrag = { [weak self] dx, dy in self?.dragResize(dx: dx, dy: dy) }
        resizeHandleView.onDragEnd = { [weak self] in self?.endResize() }

        moveHandleView.onHover = { [weak self] inside in self?.handleHover(inside) }
        moveHandleView.onDragBegin = { [weak self] in self?.beginMove() }
        moveHandleView.onDrag = { [weak self] dx, dy in self?.dragMove(dx: dx, dy: dy) }
        moveHandleView.onDragEnd = { [weak self] in self?.endMove() }
        moveHandleView.onDoubleClick = { [weak self] in self?.resetToUnderCamera() }
    }

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.screensChanged()
        }
    }

    // MARK: - Placement

    /// The one conversion from AppKit to the pure geometry.
    private var metrics: ScreenMetrics { ScreenMetrics(screen) }

    public var screenMetrics: ScreenMetrics {
        paneAssertMain("screenMetrics")
        return metrics
    }

    /// Puts the pane where `PaneLayout` says it goes for `position`, on the
    /// display this controller was given.
    public func place(position newPosition: SnapPosition) {
        paneAssertMain("place(position:)")
        position = newPosition
        applyFrame()
        relayout()
        onFrameChange?()
        onStateChange?()
    }

    public func use(screen newScreen: NSScreen) {
        paneAssertMain("use(screen:)")
        screen = newScreen
        applyFrame()
        relayout()
        onFrameChange?()
    }

    public func resize(to size: CGSize) {
        paneAssertMain("resize(to:)")
        let proposed = CGRect(origin: window.frame.origin, size: size)
        let frame = PaneLayout.clamped(proposed, to: metrics)
        withoutAnimation { window.setFrame(frame, display: true) }
        position = .custom
        savedCustom = frame
        relayout()
        onFrameChange?()
    }

    private func applyFrame() {
        let frame = PaneLayout.frame(for: position, screen: metrics, savedCustom: savedCustom)
        withoutAnimation { window.setFrame(frame, display: true) }
    }

    /// A display was added, removed or reconfigured. The pane must not stay at a
    /// frame that belonged to the old arrangement of pixels.
    private func screensChanged() {
        paneAssertMain("screensChanged")
        if !NSScreen.screens.contains(where: { $0 === screen }) {
            screen = NSScreen.main ?? NSScreen.screens.first ?? screen
        }
        applyFrame()
        relayout()
        onFrameChange?()
    }

    // MARK: - Content

    /// Shows a card. Measure and draw go through `CardRenderer`; nothing here
    /// invents type or colour.
    public func display(card newCard: Card, style newStyle: RenderStyle) {
        paneAssertMain("display(card:style:)")
        let cardChanged = newCard.id != card.id
        card = newCard
        style = newStyle
        stopAutoScroll()
        stopScrollAnimation()
        if cardChanged { scrollOffset = 0 }
        relayout()
        onStateChange?()
    }

    /// Which beat this is, for the dots. Separate from `display` because the
    /// pane shows a card, not a deck.
    public func setCardPosition(index: Int, count: Int) {
        paneAssertMain("setCardPosition(index:count:)")
        cardIndex = max(0, index)
        cardCount = max(1, count)
        relayout()
    }

    // MARK: - Scrolling

    public func scroll(direction: Int, lines: Int) {
        paneAssertMain("scroll(direction:lines:)")
        stopAutoScroll()
        stopScrollAnimation()
        guard maxScroll > 0.5, direction != 0 else { return }
        let step = lineHeight * CGFloat(max(1, lines)) * CGFloat(direction)
        let target = min(max(scrollOffset + step, 0), maxScroll)
        animateScroll(to: target)
    }

    public func toggleAutoScroll() {
        isAutoScrolling ? stopAutoScroll() : startAutoScroll()
    }

    public func startAutoScroll() {
        paneAssertMain("startAutoScroll")
        guard !isAutoScrolling else { return }
        if !window.isVisible { show() }
        guard maxScroll > 0.5 else { return }
        // Already at the end: start over rather than doing nothing visible.
        if scrollOffset >= maxScroll - 0.5 { setScrollOffset(0) }

        isAutoScrolling = true
        let tick = 1.0 / 30.0
        let timer = Timer(timeInterval: tick, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let next = self.scrollOffset + self.appearance.autoScrollSpeed * CGFloat(tick)
            if next >= self.maxScroll {
                self.setScrollOffset(self.maxScroll)
                self.stopAutoScroll()
                return
            }
            self.setScrollOffset(next)
        }
        autoTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateDots()
        onStateChange?()
    }

    public func stopAutoScroll() {
        guard isAutoScrolling else { return }
        autoTimer?.invalidate()
        autoTimer = nil
        isAutoScrolling = false
        updateDots()
        onStateChange?()
    }

    private func animateScroll(to target: CGFloat) {
        scrollTimer?.invalidate()
        let start = scrollOffset
        let duration: TimeInterval = 0.14
        let started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / duration)
            let eased = 1 - pow(1 - progress, 3)
            self.setScrollOffset(start + (target - start) * CGFloat(eased))
            if progress >= 1 {
                timer.invalidate()
                self.scrollTimer = nil
            }
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopScrollAnimation() {
        scrollTimer?.invalidate()
        scrollTimer = nil
    }

    /// Moves the body only. The window, the title and the dots do not move; the
    /// hero region of the pane stays put and the text slides under it.
    private func setScrollOffset(_ value: CGFloat) {
        let next = min(max(value, 0), maxScroll)
        guard abs(next - scrollOffset) > 0.01 else { return }
        scrollOffset = next
        withoutAnimation { bodyView.scrollOffset = next }
        updateDots()
    }

    private func updateDots() {
        dots.total = max(1, cardCount)
        dots.current = min(max(cardIndex, 0), max(0, max(1, cardCount) - 1))
        dots.color = style.textColor
        dots.moreBelow = scrollOffset < maxScroll - 0.5
        dots.moreAbove = scrollOffset > 0.5
        dots.autoScrolling = isAutoScrolling
    }

    // MARK: - Visibility

    /// One entry point for the bridge's `showPane {visible}`, hence the inverted
    /// flag.
    public func show(hidden: Bool) {
        paneAssertMain("show(hidden:)")
        hidden ? hide() : show()
    }

    public func show() {
        paneAssertMain("show")
        if !window.isVisible { applyFrame() }
        relayout()
        window.orderFrontRegardless()
        orderHandlesFront()
        onStateChange?()
    }

    public func hide() {
        paneAssertMain("hide")
        stopAutoScroll()
        stopScrollAnimation()
        hideHandles(immediately: true)
        ghostWindow.orderOut(nil)
        window.orderOut(nil)
        onStateChange?()
    }

    public var isVisible: Bool {
        paneAssertMain("isVisible")
        return window.isVisible
    }

    /// For `runDemo` only: makes the pane and its handles visible to
    /// screen-capture tools, so the demo can be screenshotted or recorded.
    /// Nothing in the app calls this — the whole point of the pane is that
    /// screen sharing cannot see it.
    func allowScreenCapture(_ allowed: Bool) {
        let type: NSWindow.SharingType = allowed ? .readOnly : .none
        window.sharingType = type
        resizeHandleWindow.sharingType = type
        moveHandleWindow.sharingType = type
        ghostWindow.sharingType = type
    }

    // MARK: - Layout

    private func geometry() -> PaneGeometry {
        PaneGeometry(
            frame: window.frame,
            screen: metrics,
            cornerRadius: appearance.cornerRadius
        )
    }

    private func relayout() {
        paneAssertMain("relayout")
        guard let host = window.contentView else { return }
        let geo = geometry()
        let size = host.bounds.size

        withoutAnimation {
            updateChrome(geo: geo, size: size)
            updateContent(geo: geo, size: size)
            updateHandles(geo: geo)
        }
    }

    private func updateChrome(geo: PaneGeometry, size: CGSize) {
        shapeHost.frame = NSRect(origin: .zero, size: size)
        shapeMask.frame = shapeHost.bounds

        let shape = PaneShape(size: size, radius: appearance.cornerRadius, bite: geo.bite)
        shapeMask.path = shape.path()

        edge.frame = NSRect(origin: .zero, size: size)
        edge.shape = shape
        edge.hairline = appearance.hairlineColor

        glass.frame = NSRect(origin: .zero, size: size)
        // The material carries the silhouette's radius when the silhouette is a
        // plain rounded rect. When the pane is flush with the top of a notched
        // display the silhouette is *square* along the top — that is what makes
        // the pane look like it runs off the screen edge — so the material keeps
        // a zero radius there and the notch mask does the shaping. Rounding it
        // would cut the two top corners off the screen's own edge.
        glass.radius = geo.bite == nil ? appearance.cornerRadius : 0
        glass.usesMaterial = appearance.background == .material
        glass.tint = appearance.effectiveTint

        contentView.frame = NSRect(origin: .zero, size: size)
    }

    private func updateContent(geo: PaneGeometry, size: CGSize) {
        let pad = appearance.padding

        var renderStyle = style
        // The pane owns one styling decision: a shadow only where there is a
        // blurred background for the text to sit on. Every colour and size is
        // the style's — nothing here forces white.
        renderStyle.shadow = appearance.textShadow && appearance.background == .material

        let hasTitle = !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let floorSize = min(renderStyle.minFontSize, renderStyle.fontSize)

        var candidate = renderStyle
        var textSize = renderStyle.fontSize
        var dotsWidth = dots.intrinsicWidth
        var titleTextHeight = titleHeight(hasTitle: hasTitle, style: candidate)
        var arrangement = geo.arrangement(
            padding: pad,
            titleHeight: titleTextHeight,
            dotsWidth: dotsWidth
        )
        var measured = CardRenderer.measure(
            card: card,
            width: arrangement.bodyRect.width,
            availableHeight: arrangement.bodyRect.height,
            style: candidate
        )

        // Auto-fit, v1's loop (`Pane.swift:962-983`) against the new renderer:
        // step the size down until the body fits the room the arrangement gives
        // it. Each step re-arranges, because a smaller title moves the body's
        // top edge in stacked mode.
        if appearance.autoFit {
            while measured.bodySize.height > arrangement.bodyRect.height + 0.01,
                  textSize > floorSize {
                textSize = max(floorSize, textSize - 0.5)
                candidate.fontSize = textSize
                titleTextHeight = titleHeight(hasTitle: hasTitle, style: candidate)
                arrangement = geo.arrangement(
                    padding: pad,
                    titleHeight: titleTextHeight,
                    dotsWidth: dotsWidth
                )
                measured = CardRenderer.measure(
                    card: card,
                    width: arrangement.bodyRect.width,
                    availableHeight: arrangement.bodyRect.height,
                    style: candidate
                )
            }
        }

        // The title height came from the same font the renderer used, so this is
        // only a guard against the two ever drifting. One correction, no loop.
        let fittedTitleHeight = PaneText.height(measured.title)
        if abs(fittedTitleHeight - titleTextHeight) > 0.5 {
            titleTextHeight = fittedTitleHeight
            arrangement = geo.arrangement(
                padding: pad,
                titleHeight: titleTextHeight,
                dotsWidth: dotsWidth
            )
        }

        rendered = measured

        // The body is measured once against the widest it will ever be; the
        // visible height is the arrangement's, and the difference is the scroll.
        let measuredHeight = bodyView.setText(measured.body, width: arrangement.bodyRect.width)
        let contentHeight = max(measuredHeight, measured.bodySize.height)
        maxScroll = max(0, contentHeight - arrangement.bodyRect.height)
        scrollOffset = min(max(scrollOffset, 0), maxScroll)

        let overflow = contentHeight > arrangement.bodyRect.height + 0.01

        if measured.body.length > 0,
           let font = measured.body.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            lineHeight = max(8, font.pointSize * (1 + candidate.lineSpacing))
        }

        // The hint has to be known before the dots' width: in flank mode the
        // dots live in a fixed strip beside the housing, and the hint needs room
        // of its own inside it.
        dots.total = max(1, cardCount)
        dots.current = min(max(cardIndex, 0), max(0, max(1, cardCount) - 1))
        dots.color = candidate.textColor
        dots.moreBelow = overflow || scrollOffset < maxScroll - 0.5
        dots.moreAbove = scrollOffset > 0.5
        dots.autoScrolling = isAutoScrolling

        let hintedDotsWidth = dots.intrinsicWidth
        if abs(hintedDotsWidth - dotsWidth) > 0.5 {
            dotsWidth = hintedDotsWidth
            arrangement = geo.arrangement(
                padding: pad,
                titleHeight: titleTextHeight,
                dotsWidth: dotsWidth
            )
        }
        lastArrangement = arrangement

        let title = measured.title
        titleLabel.isHidden = (title?.length ?? 0) == 0
        if let title, title.length > 0 {
            titleLabel.attributedStringValue = title
        }
        titleLabel.frame = arrangement.titleRect

        dots.frame = arrangement.dotsRect
        dots.needsDisplay = true

        bodyView.frame = arrangement.bodyRect
        bodyView.scrollOffset = scrollOffset
        bodyView.needsDisplay = true
    }

    /// The title's text height at `style`'s size. The renderer sets the title in
    /// `style.titleFont()`, and `PaneLayout.arrangement` wants
    /// `ceil(ascender - descender)` of exactly that face — the number the golden
    /// fixture records.
    private func titleHeight(hasTitle: Bool, style: RenderStyle) -> CGFloat {
        guard hasTitle else { return 0 }
        return RenderStyle.textHeight(of: style.titleFont())
    }

    private func updateHandles(geo: PaneGeometry) {
        resizeHandleWindow.setFrame(geo.resizeHitRect, display: false)
        moveHandleWindow.setFrame(geo.moveHandleRect, display: false)
    }

    /// A light shadow, on the material only. v1 turned shadows off entirely
    /// (`Pane.swift:876-878`), which is why the Contrast panel measured colours
    /// that never reached the screen. The pane decides *where* a shadow makes
    /// sense — it is the only object that knows what is behind the text — and
    /// `RenderStyle` decides what it looks like.
    private func withoutAnimation(_ work: () -> Void) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        work()
        NSAnimationContext.endGrouping()
    }

    // MARK: - Handles

    /// Hover over either handle shows both. They are the corner region: two
    /// 22pt windows at the pane's bottom-trailing corner, with no larger
    /// click-catching pad, so the pane stays click-through everywhere else.
    private func handleHover(_ inside: Bool) {
        paneAssertMain("handleHover")
        if inside {
            showHandles()
        } else if !dragging {
            scheduleHandleHide(after: PaneGeometry.handleExitDelay)
        }
    }

    private func showHandles() {
        hideWork?.cancel()
        hideWork = nil
        guard window.isVisible else { return }

        if !handlesVisible {
            // Windows first: they have to be on screen, and transparent rather
            // than hidden, for their tracking areas to fire. Ordering them front
            // must not make the glyphs appear — that is what the fade is for.
            orderHandlesFront()
            handlesVisible = true
            fadeHandles(to: 1)
            onStateChange?()
        }
        scheduleHandleHide(after: PaneGeometry.handleHideDelay)
    }

    private func scheduleHandleHide(after delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.dragging else { return }
            self.hideHandles(immediately: false)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func hideHandles(immediately: Bool) {
        hideWork?.cancel()
        hideWork = nil
        guard handlesVisible || immediately else { return }
        handlesVisible = false

        if immediately {
            resizeHandleView.alphaValue = 0
            moveHandleView.alphaValue = 0
            resizeHandleWindow.orderOut(nil)
            moveHandleWindow.orderOut(nil)
        } else {
            fadeHandles(to: 0)
        }
        onStateChange?()
    }

    private func orderHandlesFront() {
        guard window.isVisible else { return }
        // The windows stay fully opaque so their tracking areas work even while
        // the glyphs are invisible; the views are what fades in on hover. Without
        // this the handles would be drawn from launch until the first hover,
        // which is the opposite of hiding them in the corner.
        resizeHandleView.alphaValue = handlesVisible ? 1 : 0
        moveHandleView.alphaValue = handlesVisible ? 1 : 0
        resizeHandleWindow.alphaValue = 1
        moveHandleWindow.alphaValue = 1
        resizeHandleWindow.orderFrontRegardless()
        moveHandleWindow.orderFrontRegardless()
    }

    private func fadeHandles(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            resizeHandleView.animator().alphaValue = alpha
            moveHandleView.animator().alphaValue = alpha
        }
    }

    // MARK: - Resize drag

    private func beginResize() {
        guard !dragging else { return }
        dragging = true
        resizeStart = window.frame
        hideWork?.cancel()
        hideWork = nil
    }

    private func dragResize(dx: CGFloat, dy: CGFloat) {
        guard let start = resizeStart else { return }
        let height = start.height - dy
        let proposed = CGRect(
            x: start.minX,
            y: start.maxY - height,
            width: start.width + dx,
            height: height
        )
        // The clamp is the only limit: minimum size, screen size, on-screen.
        let frame = PaneLayout.clamped(proposed, to: metrics)
        withoutAnimation { window.setFrame(frame, display: true) }
        // Re-derive the bite from the new frame and re-cut the mask, or the
        // notch bite would stay where it was before the resize.
        relayout()
    }

    private func endResize() {
        guard dragging else { return }
        dragging = false
        resizeStart = nil
        position = .custom
        savedCustom = window.frame
        relayout()
        onFrameChange?()
        scheduleHandleHide(after: PaneGeometry.handleHideDelay)
    }

    // MARK: - Move drag

    private func beginMove() {
        guard !dragging else { return }
        dragging = true
        moveStart = window.frame
        hideWork?.cancel()
        hideWork = nil
        ghostTarget = nil

        // One window covering both snap targets, so the outlines do not jump
        // around mid-drag.
        let plan = geometry().dropPlan(proposed: window.frame)
        let union = plan.underCameraGhost.union(plan.bottomGhost)
        ghostWindow.setFrame(union.insetBy(dx: -8, dy: -8), display: false)
        updateGhosts(plan: plan)
        ghostWindow.orderFrontRegardless()
    }

    private func dragMove(dx: CGFloat, dy: CGFloat) {
        guard let start = moveStart else { return }
        let proposed = start.offsetBy(dx: dx, dy: dy)
        // The window follows the pointer exactly while dragging; only the
        // release snaps.
        let frame = PaneLayout.clamped(proposed, to: metrics)
        withoutAnimation { window.setFrame(frame, display: true) }
        relayout()
        updateGhosts(plan: geometry().dropPlan(proposed: frame))
    }

    private func updateGhosts(plan: PaneGeometry.DropPlan) {
        ghostTarget = plan.position == .custom ? nil : plan.position
        let origin = ghostWindow.frame.origin
        let targets = [SnapPosition.underCamera, .bottom].map { position -> (frame: CGRect, active: Bool) in
            let frame = plan.ghostFrame(for: position).offsetBy(dx: -origin.x, dy: -origin.y)
            return (frame, position == ghostTarget)
        }
        ghostView.show(targets: targets, radius: appearance.cornerRadius)
    }

    private func endMove() {
        guard dragging else { return }
        dragging = false
        moveStart = nil
        ghostWindow.orderOut(nil)

        // The same resolution the outline was drawn from decides where the pane
        // lands. The window is set to the plan's frame, not to a re-derived
        // approximation of it, so the promise and the delivery cannot differ.
        let plan = geometry().dropPlan(proposed: window.frame)
        // What `.custom` remembers is the size and place the user dragged to,
        // not the target's own.
        savedCustom = window.frame
        position = plan.position
        withoutAnimation { window.setFrame(plan.frame, display: true) }
        ghostTarget = nil
        relayout()
        onFrameChange?()
        scheduleHandleHide(after: PaneGeometry.handleHideDelay)
    }

    /// Double-click on the move handle: back under the camera.
    public func resetToUnderCamera() {
        paneAssertMain("resetToUnderCamera")
        position = .underCamera
        savedCustom = nil
        applyFrame()
        relayout()
        onFrameChange?()
        scheduleHandleHide(after: PaneGeometry.handleHideDelay)
    }

    // MARK: - Diagnostics

    /// One line per fact, for the demo and for the helper's log. Reading the
    /// pane back is the only way to know the mask, the handles and the text all
    /// agree about where the pane is.
    public func layoutDescription() -> String {
        paneAssertMain("layoutDescription")
        let geo = geometry()
        let frame = window.frame
        var lines: [String] = []
        lines.append("screen \(Int(metrics.frame.width))x\(Int(metrics.frame.height))"
                     + " notch \(metrics.notchRect.map { "\($0)" } ?? "none")")
        lines.append("pane   \(frame) position \(position) visible \(window.isVisible)")
        lines.append("bite   \(geo.bite.map { "\($0)" } ?? "none")"
                     + " hasNotch \(metrics.hasNotch)")
        if let a = lastArrangement {
            lines.append("mode   \(a.mode) title \(a.titleRect) dots \(a.dotsRect) body \(a.bodyRect)")
        }
        lines.append("resize \(geo.resizeHandleRect) hit \(geo.resizeHitRect)")
        lines.append("move   \(geo.moveHandleRect) clearOfBite \(!geo.intersectsBite(geo.handleRegion))")
        lines.append("glass  \(glass.materialDescription) \(glass.usesMaterial && glass.materialIsVisible ? "visible" : "HIDDEN")"
                     + " radius \(glass.radius)"
                     + " tint \(format(appearance.tint.alphaComponent))"
                     + " × opacity \(format(appearance.opacity))"
                     + " = \(format(appearance.effectiveTint.alphaComponent))")
        lines.append("specular top highlight 0.30 → 0 by 40%, bottom shade 0.10, hairline \(appearance.hairlineColor == nil ? "off" : "on")")
        lines.append(contentsOf: surfaceChecks())
        lines.append("content height maxScroll \(maxScroll) overflow \(rendered?.overflow ?? false)"
                     + " handles \(handlesVisible ? "up" : "hidden")")
        return lines.joined(separator: "\n")
    }

    /// The surface assertions from the glass rework, as printable lines.
    ///
    /// They are checks rather than prose because "it seems opaque" is a claim
    /// about numbers: how much alpha is over the blur, whether the blur is there
    /// at all, and whether the text still has contrast once the tint is
    /// composited over the worst-case desktop.
    public func surfaceChecks() -> [String] {
        paneAssertMain("surfaceChecks")
        let tintAlpha = appearance.tint.alphaComponent
        let effective = appearance.effectiveTint.alphaComponent
        let contrast = appearance.contrastRatio(of: style.textColor)
        let materialOK = !glass.usesMaterial || glass.materialIsVisible

        return [
            check("tint alpha \(format(tintAlpha)) ≤ 0.32", tintAlpha <= 0.32 + 0.0001),
            check("effective alpha \(format(effective)) ≤ 0.30", effective <= 0.30 + 0.0001),
            check("material \(glass.materialDescription) on screen", materialOK),
            check("contrast over mid-grey \(format(contrast)):1 ≥ 4.5:1", contrast >= 4.5),
        ]
    }

    private func check(_ what: String, _ passed: Bool) -> String {
        "check  \(passed ? "PASS" : "FAIL")  \(what)"
    }

    private func format(_ value: CGFloat) -> String {
        String(format: "%.3f", Double(value))
    }
}

// MARK: - AppKit ↔ pure geometry

public extension ScreenMetrics {
    /// The display as the layout wants it. Every value v1 read directly off
    /// `NSScreen` (`Pane.swift:570-579`) comes from here, and nothing else.
    init(_ screen: NSScreen) {
        self.init(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
    }
}

/// Main-thread enforcement, in debug builds. `assert` rather than
/// `precondition`: a presenter's helper should not die mid-talk if a caller
/// gets this wrong once, but every path that touches AppKit says so.
@inline(__always)
func paneAssertMain(_ what: @autoclosure () -> String = "") {
    assert(Thread.isMainThread, "SpeakEasyPane: \(what()) must run on the main thread")
}
