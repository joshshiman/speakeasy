import AppKit
import SpeakEasyModel

/// A card, styled and (optionally) measured. What the pane draws and what the
/// canvas preview rasterises; there is no second renderer.
public struct RenderedCard {
    public var title: NSAttributedString?
    public var body: NSAttributedString
    /// The body laid out at the requested width. Height is the real laid-out
    /// height, rounded up, so a caller can reserve exactly this much.
    public var bodySize: CGSize
    /// True when the body is taller than the height budget it was measured
    /// against. Drives the pane's "more below" hint.
    public var overflow: Bool

    public init(
        title: NSAttributedString? = nil,
        body: NSAttributedString,
        bodySize: CGSize,
        overflow: Bool
    ) {
        self.title = title
        self.body = body
        self.bodySize = bodySize
        self.overflow = overflow
    }
}

public enum RenderError: Error, CustomStringConvertible {
    case bitmapUnavailable
    case encodingFailed

    public var description: String {
        switch self {
        case .bitmapUnavailable: return "could not create the bitmap context for the preview"
        case .encodingFailed: return "could not encode the preview as PNG"
        }
    }
}

/// The one markdown renderer: cards in, attributed strings out, measured and
/// drawn through a single `NSLayoutManager`.
///
/// The architecture is v1's `PaneBodyView` (v1 `Pane.swift:55-103`), which is
/// the part v1 got right: one layout manager measures *and* draws, so the last
/// line can never be clipped by a measurement that disagreed with the text
/// field's cell insets. This file keeps that shape but not the code — v1's
/// inline regexes were the bug (`_snake_case_`, `***x***`), so they are
/// replaced by the scanner in `InlineMarkdown.swift`.
public enum CardRenderer {

    // MARK: - Building

    /// Build the styled strings. Pure: no drawing, no layout, same inputs give
    /// the same attributed strings every time.
    public static func attributed(
        card: Card,
        style: RenderStyle
    ) -> (title: NSAttributedString?, body: NSAttributedString) {
        (title: title(card.title, style: style), body: body(card.body, style: style))
    }

    /// Measure a card at a width and against a height budget. The height is the
    /// layout manager's `usedRect`, not a line count.
    public static func measure(
        card: Card,
        width: CGFloat,
        availableHeight: CGFloat,
        style: RenderStyle
    ) -> RenderedCard {
        let strings = attributed(card: card, style: style)
        let size = size(of: strings.body, width: width)
        let overflow = availableHeight.isFinite && size.height > availableHeight + 0.01
        return RenderedCard(title: strings.title, body: strings.body,
                            bodySize: size, overflow: overflow)
    }

    // MARK: - Drawing

    /// Draw into a context. Used by the pane's own body view and by the PNG
    /// preview, so both show exactly the same thing.
    ///
    /// `rect` is the body's area in the context's current coordinate space, and
    /// `titleRect` (optional) the title's. When the current graphics context is
    /// already flipped (an `isFlipped` view) the rects are read as top-down;
    /// otherwise they are ordinary bottom-left-origin rects and the text is
    /// flipped internally. Either way the body is drawn from the top of its
    /// rect downward and clipped to the rect's height.
    public static func draw(
        _ rendered: RenderedCard,
        in rect: CGRect,
        titleRect: CGRect?,
        style: RenderStyle,
        context: CGContext
    ) {
        guard rect.width > 0.5, rect.height > 0.5 else { return }

        let alreadyFlipped = NSGraphicsContext.current?.isFlipped ?? false
        let previous = NSGraphicsContext.current

        context.saveGState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer {
            NSGraphicsContext.current = previous
            context.restoreGState()
        }

        let bodyOrigin: CGPoint
        let titleLocal: CGRect?
        if alreadyFlipped {
            bodyOrigin = CGPoint(x: rect.minX, y: rect.minY)
            titleLocal = titleRect
        } else {
            // Put the top-left of `rect` at the local origin with y running
            // downward, so the layout manager and the ruler agree.
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            bodyOrigin = .zero
            if let titleRect {
                titleLocal = CGRect(
                    x: titleRect.minX - rect.minX,
                    y: rect.maxY - titleRect.maxY,
                    width: titleRect.width,
                    height: titleRect.height
                )
            } else {
                titleLocal = nil
            }
        }

        paintTitle(rendered.title, in: titleLocal, style: style)
        paint(rendered.body, topLeft: bodyOrigin, width: rect.width, height: rect.height, style: style)
    }

    /// Rasterise a card for the canvas. Same code path as the pane: measure,
    /// build one layout manager, draw.
    ///
    /// Pixel dimensions are `width * scale` by `height * scale`; the title, if
    /// the card has one, is drawn at the top and the body below it. The output
    /// is deterministic: identical inputs produce identical bytes.
    public static func png(
        card: Card,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat,
        style: RenderStyle
    ) throws -> Data {
        let pointWidth = max(1, width)
        let pointHeight = max(1, height)
        let factor = max(0.1, scale)
        let pixelWidth = max(1, Int((pointWidth * factor).rounded()))
        let pixelHeight = max(1, Int((pointHeight * factor).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { throw RenderError.bitmapUnavailable }
        rep.size = NSSize(width: pointWidth, height: pointHeight)

        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
            throw RenderError.bitmapUnavailable
        }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(CGRect(x: 0, y: 0, width: pointWidth, height: pointHeight))

        let rendered = measure(card: card, width: pointWidth,
                               availableHeight: pointHeight, style: style)
        let titleHeight = rendered.title.map { ceil(size(of: $0, width: pointWidth).height) } ?? 0
        let gap = titleHeight > 0 ? style.fontSize * 0.35 : 0
        let titleRect = titleHeight > 0
            ? CGRect(x: 0, y: pointHeight - titleHeight, width: pointWidth, height: titleHeight)
            : nil
        let bodyHeight = max(1, pointHeight - titleHeight - gap)
        draw(rendered,
             in: CGRect(x: 0, y: 0, width: pointWidth, height: bodyHeight),
             titleRect: titleRect,
             style: style,
             context: graphics.cgContext)

        NSGraphicsContext.current = previous

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw RenderError.encodingFailed
        }
        return data
    }

    // MARK: - Title

    private static func title(_ text: String, style: RenderStyle) -> NSAttributedString? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // A title is one line; a newline in the model's title would corrupt the
        // header row, so fold it rather than draw it.
        let single = trimmed
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.lineSpacing = 0
        paragraph.paragraphSpacing = 0

        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.titleFont(),
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraph,
        ]
        if let shadow = style.textShadow() { attributes[.shadow] = shadow }
        return NSAttributedString(string: single, attributes: attributes)
    }

    // MARK: - Body: blocks

    private enum BlockKind: Equatable {
        case paragraph
        case heading(level: Int)
        case listItem(level: Int, marker: String)
        case quote
    }

    private struct Block {
        var kind: BlockKind
        var lines: [String]
        /// Blank source lines between the previous block and this one.
        var blanksBefore: Int
    }

    private struct LineInfo {
        var kind: BlockKind?
        var content: String
    }

    private static func body(_ text: String, style: RenderStyle) -> NSAttributedString {
        let blocks = blocks(from: text)
        let out = NSMutableAttributedString()
        guard !blocks.isEmpty else { return out }

        for (index, block) in blocks.enumerated() {
            let first = index == 0

            // Each blank source line keeps its own line of space, so a blank
            // line in the author's notes is still a visible break rather than a
            // 4pt nudge. Leading and trailing blank lines are dropped by the
            // block builder, so this never adds a gap at the top or bottom.
            for _ in 0..<block.blanksBefore {
                out.append(emptyParagraph(style: style))
            }

            let paragraph = paragraphStyle(for: block, first: first, style: style)
            let base = attributes(for: block, paragraph: paragraph, style: style)

            if case let .listItem(_, marker) = block.kind {
                out.append(NSAttributedString(string: marker + "\t", attributes: base))
            }

            for (lineIndex, line) in block.lines.enumerated() {
                if lineIndex > 0 {
                    // A soft line break inside a block: same paragraph, no
                    // paragraph spacing, so consecutive notes lines stay tight.
                    out.append(NSAttributedString(string: "\u{2028}", attributes: base))
                }
                appendInline(line, base: base, block: block, style: style, to: out)
            }

            if index < blocks.count - 1 {
                // The terminator carries the block's font and paragraph style;
                // a bare "\n" would fall back to 12pt Helvetica and change the
                // height of the line above it.
                out.append(NSAttributedString(string: "\n", attributes: base))
            }
        }
        return out
    }

    private static func blocks(from text: String) -> [Block] {
        let normalised = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalised.components(separatedBy: "\n")

        var blocks: [Block] = []
        var current: Block?
        var blanks = 0

        func closeCurrent() {
            guard let block = current else { return }
            blocks.append(block)
            current = nil
        }

        for raw in lines {
            let info = classify(raw)
            guard let kind = info.kind else {
                // Blank line: end the group, count the gap for whatever comes
                // next. Leading blanks never become a gap.
                closeCurrent()
                if !blocks.isEmpty { blanks += 1 }
                continue
            }

            switch kind {
            case .paragraph, .quote:
                if var block = current, block.kind == kind {
                    block.lines.append(info.content)
                    current = block
                    continue
                }
                closeCurrent()
                current = Block(kind: kind, lines: [info.content], blanksBefore: blanks)
            case .heading, .listItem:
                closeCurrent()
                blocks.append(Block(kind: kind, lines: [info.content], blanksBefore: blanks))
            }
            blanks = 0
        }
        closeCurrent()
        return blocks
    }

    /// Classify one source line. Trailing whitespace is dropped (every source
    /// line is a break already), leading indentation decides list depth.
    private static func classify(_ raw: String) -> LineInfo {
        let line = String(raw.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())

        // Indentation, counted in spaces with a tab worth four.
        var indent = 0.0
        var rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" {
            indent += first == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        if rest.isEmpty { return LineInfo(kind: nil, content: "") }

        // Quote, before lists: "> - x" is a quote whose text is a bullet, not a
        // list item.
        if rest.first == ">" {
            var content = rest.dropFirst()
            if content.first == " " { content = content.dropFirst() }
            return LineInfo(kind: .quote, content: String(content))
        }

        // Headings: exactly one to three hashes and a space. `####` is not in
        // the subset, so it stays literal text.
        if rest.first == "#" {
            let hashes = rest.prefix(while: { $0 == "#" }).count
            if hashes >= 1, hashes <= 3, rest.dropFirst(hashes).first == " " {
                return LineInfo(
                    kind: .heading(level: hashes),
                    content: String(rest.dropFirst(hashes + 1))
                )
            }
        }

        // List items: "- ", "* " or "1. " (the number is kept as written).
        let level = min(Int(indent) / 2, 8)
        if let bullet = listMarker(rest) {
            return LineInfo(kind: .listItem(level: level, marker: bullet.marker),
                            content: bullet.content)
        }

        return LineInfo(kind: .paragraph, content: String(rest))
    }

    private static func listMarker(_ text: Substring) -> (marker: String, content: String)? {
        guard let first = text.first else { return nil }
        if first == "-" || first == "*" {
            let after = text.dropFirst()
            guard let space = after.first, space == " " || space == "\t" else { return nil }
            return ("•", String(after.drop(while: { $0 == " " || $0 == "\t" })))
        }
        // Ordered: digits followed by "."
        let digits = text.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let after = text.dropFirst(digits.count)
        guard after.first == "." else { return nil }
        let remainder = after.dropFirst()
        guard let space = remainder.first, space == " " || space == "\t" else { return nil }
        let content = remainder.drop(while: { $0 == " " || $0 == "\t" })
        guard !content.isEmpty else { return nil }
        return ("\(digits).", String(content))
    }

    // MARK: - Body: attributes

    /// The base attributes for every run in a block: font, colour, paragraph
    /// style, optional shadow, and the marker that lets `draw` paint a quote's
    /// left rule.
    private static func attributes(
        for block: Block,
        paragraph: NSParagraphStyle,
        style: RenderStyle
    ) -> [NSAttributedString.Key: Any] {
        let size: CGFloat
        let colour: NSColor
        let font: NSFont

        switch block.kind {
        case let .heading(level):
            size = style.subheadSize(level: level)
            colour = style.headingColor
            font = style.subheadFont(level: level)
        case .quote:
            size = style.fontSize
            colour = style.quoteColor
            font = style.bodyFont(size: size)
        default:
            size = style.fontSize
            colour = style.textColor
            font = style.bodyFont(size: size)
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: colour,
            .paragraphStyle: paragraph,
        ]
        if let shadow = style.textShadow() { attributes[.shadow] = shadow }
        if block.kind == .quote { attributes[.speakEasyQuoteRule] = style.quoteRuleColor }
        return attributes
    }

    private static func appendInline(
        _ line: String,
        base: [NSAttributedString.Key: Any],
        block: Block,
        style: RenderStyle,
        to out: NSMutableAttributedString
    ) {
        let size: CGFloat
        let colour: NSColor
        switch block.kind {
        case let .heading(level):
            size = style.subheadSize(level: level)
            colour = style.headingColor
        case .quote:
            size = style.fontSize
            colour = style.quoteColor
        default:
            size = style.fontSize
            colour = style.textColor
        }

        for run in InlineMarkdown.runs(in: line) {
            var attributes = base
            if run.traits.contains(.code) {
                attributes[.font] = style.codeFont(size: size)
                attributes[.foregroundColor] = style.codeColor
                attributes[.backgroundColor] = style.codeBackground
            } else {
                let bold = run.traits.contains(.bold)
                let italic = run.traits.contains(.italic)
                switch (bold, italic) {
                case (true, true): attributes[.font] = style.boldItalicFont(size: size)
                case (true, false): attributes[.font] = style.boldFont(size: size)
                case (false, true): attributes[.font] = style.italicFont(size: size)
                default: attributes[.font] = style.bodyFont(size: size)
                }
                attributes[.foregroundColor] = colour
            }
            if run.traits.contains(.underlined) {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = attributes[.foregroundColor] as? NSColor ?? colour
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
    }

    private static func paragraphStyle(
        for block: Block,
        first: Bool,
        style: RenderStyle
    ) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacingPoints
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .natural

        switch block.kind {
        case .paragraph:
            paragraph.paragraphSpacing = style.paragraphSpacingPoints

        case let .heading(level):
            // Tighter above than below: a subhead belongs to the text under it.
            paragraph.paragraphSpacingBefore = first ? 0 : style.fontSize * 0.3
            paragraph.paragraphSpacing = style.fontSize * (level == 1 ? 0.5 : 0.42)

        case let .listItem(level, marker):
            let step = style.fontSize * style.listIndent
            let base = CGFloat(level) * step
            let markerWidth = ceil((marker as NSString).size(withAttributes: [
                .font: style.bodyFont(size: style.fontSize)
            ]).width)
            let hang = max(style.fontSize * 0.9, markerWidth + style.fontSize * 0.45)
            paragraph.firstLineHeadIndent = base
            paragraph.headIndent = base + hang
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: base + hang, options: [:])]
            paragraph.paragraphSpacing = style.paragraphSpacingPoints * 0.4

        case .quote:
            let inset = style.fontSize * style.quoteIndent
            paragraph.firstLineHeadIndent = inset
            paragraph.headIndent = inset
            paragraph.paragraphSpacing = style.paragraphSpacingPoints
        }

        return paragraph
    }

    private static func emptyParagraph(style: RenderStyle) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 0
        paragraph.paragraphSpacing = 0
        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.bodyFont(),
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraph,
        ]
        if let shadow = style.textShadow() { attributes[.shadow] = shadow }
        return NSAttributedString(string: "\n", attributes: attributes)
    }

    // MARK: - Layout

    /// One storage, one layout manager, one container — the whole measurement
    /// story. `lineFragmentPadding` is zero so the container width is the text
    /// width, and `usesFontLeading` matches v1.
    private static func layout(
        _ text: NSAttributedString,
        width: CGFloat,
        height: CGFloat
    ) -> (manager: NSLayoutManager, container: NSTextContainer, storage: NSTextStorage) {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(
            size: CGSize(width: max(1, width), height: max(1, height))
        )
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return (manager, container, storage)
    }

    private static func size(of text: NSAttributedString, width: CGFloat) -> CGSize {
        let pointWidth = max(1, width)
        guard text.length > 0 else { return CGSize(width: pointWidth, height: 0) }
        let box = layout(text, width: pointWidth, height: .greatestFiniteMagnitude)
        let used = box.manager.usedRect(for: box.container)
        return CGSize(width: pointWidth, height: ceil(used.height))
    }

    // MARK: - Painting

    private static func paintTitle(
        _ title: NSAttributedString?,
        in rect: CGRect?,
        style: RenderStyle
    ) {
        guard let title, let rect, rect.width > 1, rect.height > 1 else { return }
        let used = size(of: title, width: rect.width).height
        let offset = max(0, (rect.height - min(used, rect.height)) / 2)
        paint(title,
              topLeft: CGPoint(x: rect.minX, y: rect.minY + offset),
              width: rect.width,
              height: rect.height - offset,
              style: style)
    }

    /// Draw one attributed string into the current (flipped) context. The
    /// container's height is the space available, so text past the bottom is
    /// dropped by the layout manager — the same clip the measurement predicts.
    private static func paint(
        _ text: NSAttributedString,
        topLeft: CGPoint,
        width: CGFloat,
        height: CGFloat,
        style: RenderStyle
    ) {
        guard text.length > 0, width > 1, height > 1 else { return }
        let box = layout(text, width: width, height: height)
        let glyphs = box.manager.glyphRange(for: box.container)
        guard glyphs.length > 0 else { return }

        box.manager.drawBackground(forGlyphRange: glyphs, at: topLeft)
        drawQuoteRules(manager: box.manager, container: box.container,
                       storage: box.storage, origin: topLeft, style: style)
        box.manager.drawGlyphs(forGlyphRange: glyphs, at: topLeft)
    }

    /// The quote's left rule. It is drawn, not a text attribute, because
    /// TextKit has no "vertical rule beside these lines" primitive: find every
    /// run carrying the rule marker, take the glyphs' bounding rect, paint a bar
    /// at its left edge. Runs of consecutive quote paragraphs merge naturally
    /// because the attribute enumeration is maximal.
    private static func drawQuoteRules(
        manager: NSLayoutManager,
        container: NSTextContainer,
        storage: NSTextStorage,
        origin: CGPoint,
        style: RenderStyle
    ) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }

        storage.enumerateAttribute(.speakEasyQuoteRule, in: full, options: []) { value, range, _ in
            guard let colour = value as? NSColor else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
            guard box.height > 0 else { return }

            let barWidth = max(1.5, style.fontSize * 0.09)
            let x = origin.x + box.minX - style.fontSize * 0.32 - barWidth
            let bar = CGRect(
                x: x,
                y: origin.y + box.minY + 1,
                width: barWidth,
                height: max(1, box.height - 2)
            )
            colour.setFill()
            NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }
}

public extension NSAttributedString.Key {
    /// Set on quote text by the renderer so `CardRenderer.draw` can paint the
    /// left rule. Exposed only so checks (and any other styling pass) can see
    /// that a paragraph was recognised as a quote.
    static let speakEasyQuoteRule = NSAttributedString.Key("SpeakEasyQuoteRule")
}
