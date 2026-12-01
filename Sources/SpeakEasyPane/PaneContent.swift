import AppKit

/// The card body, measured and drawn by the same TextKit objects.
///
/// This is v1's `PaneBodyView` (`Pane.swift:47-113`) and the reason it is not a
/// wrapping `NSTextField` still holds: a text field insets its text and wraps a
/// few points narrower than `boundingRect` thinks, so the measurement says
/// everything fits while the field clips the last line. Laying out and drawing
/// through one `NSLayoutManager` makes that mismatch impossible, and DESIGN-FLOW
/// lists it under "what v1 got right".
///
/// The view is only ever as tall as the visible body rect and draws the text
/// shifted by `scrollOffset`, so a long card never becomes a very tall layer.
final class PaneBodyView: NSView {

    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(
        size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude)
    )

    var scrollOffset: CGFloat = 0 {
        didSet { if scrollOffset != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.addTextContainer(container)
        layoutManager.usesFontLeading = true
        storage.addLayoutManager(layoutManager)
    }

    required init?(coder: NSCoder) { fatalError("PaneBodyView is built in code") }

    /// TextKit lays out top-down, so draw in a flipped space.
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// Purely visual. The window is click-through; this makes sure nothing in
    /// the view tree re-enables hit testing.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Lays out `text` at `width` and returns the height it really occupies.
    /// Leaves the text in place, so the last call is what gets drawn.
    @discardableResult
    func setText(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        container.size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        storage.setAttributedString(text)
        layoutManager.ensureLayout(for: container)
        needsDisplay = true
        return text.length == 0 ? 0 : ceil(layoutManager.usedRect(for: container).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()

        let origin = NSPoint(x: 0, y: -scrollOffset)
        let visible = NSRect(
            x: 0,
            y: scrollOffset,
            width: bounds.width,
            height: bounds.height
        )
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        if glyphs.length > 0 {
            layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

/// The page indicator: dots for a handful of cards, a count once there are too
/// many, and the "more below" hint when the card overflows.
///
/// Ported from v1's `PageDotsView` (`Pane.swift:123-168`) plus the scroll glyph
/// v1 drew in a separate label (`:1060-1077`). It is one view because the hint
/// and the dots share a row and the hint has to reserve room inside the dots'
/// intrinsic width — otherwise the two would overlap in the right-hand flank.
final class PaneDotsView: NSView {

    var total = 1 { didSet { needsDisplay = true } }
    var current = 0 { didSet { needsDisplay = true } }
    var color: NSColor = .white { didSet { needsDisplay = true } }
    /// There is more body below the fold.
    var moreBelow = false { didSet { needsDisplay = true } }
    /// There is body above the fold.
    var moreAbove = false { didSet { needsDisplay = true } }
    var autoScrolling = false { didSet { needsDisplay = true } }

    private let maxDots = 12
    private let dot: CGFloat = 5
    private let gap: CGFloat = 5
    /// v1 reserved 22pt for the hint.
    private let hintSlot: CGFloat = 22
    private let hintWidth: CGFloat = 12
    private let hintGap: CGFloat = 4
    private let countWidth: CGFloat = 52

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var usesDots: Bool { total <= maxDots }

    var showsHint: Bool { autoScrolling || moreBelow || moreAbove }

    private var dotsWidth: CGFloat {
        guard total > 0 else { return 0 }
        return usesDots
            ? CGFloat(total) * dot + CGFloat(max(total - 1, 0)) * gap
            : countWidth
    }

    /// The width the layout must reserve: dots plus the hint's slot.
    var intrinsicWidth: CGFloat {
        dotsWidth + (showsHint ? hintWidth + hintGap : 0)
    }

    private func scrollGlyph() -> String {
        if autoScrolling { return "\u{25B6}" } // ▶
        switch (moreAbove, moreBelow) {
        case (true, true):   return "\u{2195}" // ↕
        case (false, true):  return "\u{25BE}" // ▾
        case (true, false):  return "\u{25B4}" // ▴
        case (false, false): return ""
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard total > 0 else { return }

        if showsHint {
            let glyph = scrollGlyph()
            let font = NSFont.systemFont(ofSize: 10, weight: .medium)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color.withAlphaComponent(0.55),
            ]
            let size = (glyph as NSString).size(withAttributes: attributes)
            let rect = NSRect(
                x: hintSlot - hintWidth,
                y: (bounds.height - size.height) / 2,
                width: hintWidth,
                height: size.height
            )
            (glyph as NSString).draw(in: rect, withAttributes: attributes)
        }

        let dotsLeft = bounds.width - dotsWidth
        let y = (bounds.height - dot) / 2

        if !usesDots {
            let text = "\(min(current + 1, total))/\(total)"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: color.withAlphaComponent(0.65),
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(
                at: NSPoint(x: dotsLeft, y: (bounds.height - size.height) / 2),
                withAttributes: attributes
            )
            return
        }

        var x = dotsLeft
        for i in 0..<total {
            let r = NSRect(x: x, y: y, width: dot, height: dot)
            let path = NSBezierPath(ovalIn: r)
            if i == current {
                color.withAlphaComponent(0.95).setFill()
            } else {
                color.withAlphaComponent(0.32).setFill()
            }
            path.fill()
            x += dot + gap
        }
    }
}

/// Text height the way `PaneLayout.arrangement` wants it: the *text* height,
/// i.e. `ceil(ascender - descender)`, not a frame the label would like.
enum PaneText {
    static func height(_ string: NSAttributedString?) -> CGFloat {
        guard let string, string.length > 0,
              let font = string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        else { return 0 }
        return height(of: font)
    }

    static func height(of font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender)
    }
}
