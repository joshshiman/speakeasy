import AppKit
import SpeakEasyLayout
import SpeakEasyModel
import SpeakEasyRender

/// A pane you can look at.
///
/// `runDemo` builds the real window — real material, real notch mask, real
/// handles — and runs `NSApplication`, so `speakeasy-native --pane-demo` can
/// hand it a card. It is deliberately small: an app delegate, three cards and a
/// handful of keys.
///
/// Keys: N next card, S/W scroll, M move between snap positions, H warp the
/// pointer onto the move handle (to see the hover fade without a mouse), Q quit.
extension PaneController {

    /// Keeps the delegate alive; `NSApplication.delegate` does not.
    private static var demoDelegate: AnyObject?

    public static func runDemo(card: Card? = nil) {
        paneAssertMain("runDemo")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = PaneController()
        let cards = card.map { [$0] } ?? demoCards
        let delegate = PaneDemoDelegate(controller: controller, cards: cards)

        demoDelegate = delegate
        app.delegate = delegate
        app.run()
    }

    private static var demoCards: [Card] {
        [
            Card(
                title: "Cash application, part 1",
                body: """
                - Invoice arrives as PDF
                - Agent extracts line items
                - **Leaves an audit trail** in watsonx
                """
            ),
            Card(
                title: "Exceptions",
                body: """
                If the extraction confidence is under 0.8, route to a human.

                - Low confidence
                - Missing PO number
                - Duplicate invoice
                - Currency mismatch
                - Vendor not in the master file
                - Tax code unresolved
                - Payment terms not on file
                - Amount above the approval limit
                - Bank details changed since last run
                - Invoice date in the future
                - Line item total does not tie to the header
                - Manual override by an approver
                """
            ),
            Card(),
        ]
    }
}

private final class PaneDemoDelegate: NSObject, NSApplicationDelegate {

    private let controller: PaneController
    private let cards: [Card]
    private var index = 0
    private var keyMonitor: Any?
    private var backdrop: PaneBackdrop?
    private var checksRun = false

    private let style = RenderStyle(
        fontSize: 17,
        minFontSize: 11,
        lineSpacing: 0.16,
        paragraphSpacing: 0.26,
        textColor: NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 1),
        // The pane never overrides this colour. If the Contrast panel measures
        // it, it is the colour that reaches the screen.
        headingColor: NSColor(srgbRed: 0.63, green: 0.77, blue: 0.98, alpha: 1)
    )

    init(controller: PaneController, cards: [Card]) {
        self.controller = controller
        self.cards = cards
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only so this demo can be looked at with a screen-capture tool. The
        // shipping pane keeps `sharingType = .none` on every window.
        controller.allowScreenCapture(true)

        let environment = ProcessInfo.processInfo.environment
        if environment["PANE_DEMO_POSITION"] == "bottom" {
            controller.place(position: .bottom)
        }

        NSApp.activate(ignoringOtherApps: true)
        controller.show()
        let start = Int(environment["PANE_DEMO_INDEX"] ?? "") ?? 0
        show(index: min(max(start, 0), cards.count - 1))

        // A desktop to put behind the glass. Light and dark are both worth
        // looking at: the tint has to leave enough of either one visible for the
        // surface to read as glass. It is a plain window one level below the
        // pane, so it is what the material samples.
        if let tone = environment["PANE_DEMO_BACKDROP"], tone != "none" {
            let backdrop = PaneBackdrop(
                tone: tone == "light" ? .light : .dark,
                frame: controller.currentFrame.insetBy(dx: -150, dy: -150)
            )
            backdrop.orderFrontRegardless()
            self.backdrop = backdrop
        }

        // Headless-ish verification hooks: nothing here is needed to look at the
        // pane by hand, but they let a script drive it without a keyboard.
        if let seconds = TimeInterval(environment["PANE_DEMO_EXIT"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { NSApp.terminate(nil) }
        }
        if environment["PANE_DEMO_HOVER"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.hoverHandle() }
        }
        if let lines = Int(environment["PANE_DEMO_SCROLL"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.controller.scroll(direction: 1, lines: lines)
            }
        }
        if let size = environment["PANE_DEMO_RESIZE"] {
            let parts = size.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.controller.resize(to: CGSize(width: parts[0], height: parts[1]))
                    print(self?.controller.layoutDescription() ?? "")
                }
            }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "n":
                self.show(index: (self.index + 1) % self.cards.count)
                return nil
            case "s":
                self.controller.scroll(direction: 1, lines: 3)
                return nil
            case "w":
                self.controller.scroll(direction: -1, lines: 3)
                return nil
            case "m":
                let next: SnapPosition = self.controller.position == .underCamera ? .bottom : .underCamera
                self.controller.place(position: next)
                print(self.controller.layoutDescription())
                return nil
            case "h":
                self.hoverHandle()
                return nil
            case "q":
                NSApp.terminate(nil)
                return nil
            default:
                if event.keyCode == 53 { // Escape
                    NSApp.terminate(nil)
                    return nil
                }
                return event
            }
        }
    }

    private func show(index: Int) {
        self.index = index
        controller.display(card: cards[index], style: style)
        controller.setCardPosition(index: index, count: cards.count)
        print(controller.layoutDescription())

        // An assertion, not a note in the log: if the surface is opaque again,
        // the demo says so and stops instead of being squinted at.
        if !checksRun {
            checksRun = true
            let failures = controller.surfaceChecks().filter { $0.contains("FAIL") }
            if !failures.isEmpty {
                print("DEMO: pane surface checks failed: \(failures.joined(separator: "; "))")
                exit(3)
            }
        }
    }

    /// Puts the pointer on the move handle, which is the only way to exercise
    /// the hover path without a hand on the trackpad.
    private func hoverHandle() {
        let geo = PaneGeometry(
            frame: controller.currentFrame,
            screen: controller.screenMetrics,
            cornerRadius: controller.appearance.cornerRadius
        )
        let handle = geo.moveHandleRect
        // Core Graphics global coordinates are top-left origin; the screen
        // frames the pane uses are bottom-left. This display sits at 0,0.
        let topLeft = CGPoint(
            x: handle.midX,
            y: controller.screenMetrics.frame.maxY - handle.midY
        )
        CGWarpMouseCursorPosition(topLeft)
        print("warped pointer to \(handle) (cg \(topLeft))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            print("after hover: adjusting \(self.controller.paneState.adjusting)")
            print(self.controller.layoutDescription())
        }
    }
}

/// A desktop for the demo to put behind the pane.
///
/// It exists because "is this glass?" cannot be answered against one flat
/// wallpaper: the point of a material is that what is behind it is visibly
/// *there* and visibly softened. Stripes and 96pt text make both obvious, and
/// `light` vs `dark` is the contrast worst case.
private final class PaneBackdrop: NSWindow {

    enum Tone {
        case light
        case dark
    }

    init(tone: Tone, frame: NSRect) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = true
        hasShadow = false
        ignoresMouseEvents = true
        // One level under the pane, so it is what the pane's material samples.
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        contentView = PaneBackdropView(tone: tone)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PaneBackdropView: NSView {

    private let tone: PaneBackdrop.Tone

    init(tone: PaneBackdrop.Tone) {
        self.tone = tone
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("PaneBackdropView is built in code") }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let light = tone == .light
        let base = light
            ? NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1)
        base.setFill()
        bounds.fill()

        let ink = light
            ? NSColor.black.withAlphaComponent(0.09)
            : NSColor.white.withAlphaComponent(0.13)
        ink.setFill()
        let step: CGFloat = 26
        var x = -bounds.height
        while x < bounds.width {
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: x, y: 0))
            stripe.line(to: NSPoint(x: x + step / 2, y: 0))
            stripe.line(to: NSPoint(x: x + step / 2 + bounds.height, y: bounds.height))
            stripe.line(to: NSPoint(x: x + bounds.height, y: bounds.height))
            stripe.close()
            stripe.fill()
            x += step
        }

        let label = light ? "LIGHT DESKTOP" : "DARK DESKTOP"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 96, weight: .black),
            .foregroundColor: light
                ? NSColor.black.withAlphaComponent(0.72)
                : NSColor.white.withAlphaComponent(0.80),
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }
}
