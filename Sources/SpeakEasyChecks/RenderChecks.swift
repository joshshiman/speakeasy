import AppKit
import Foundation
import SpeakEasyModel
import SpeakEasyRender

/// The markdown renderer against the subset table in `DESIGN-FLOW.md`, plus the
/// regressions v1 shipped with, plus the measure/draw agreement that decides
/// whether the pane shows its "more below" hint or clips the last line.
///
/// Everything asserts on attributes — font traits, paragraph indents, colours —
/// not on the string alone, because the string was already right in v1 while the
/// rendering was wrong.
enum RenderChecks {

    static func run() {
        inlineSubset()
        headings()
        lists()
        quotes()
        paragraphs()
        regressions()
        stylePlumbing()
        measurement()
        drawing()
        previews()
        unicode()
    }

    // MARK: - Helpers

    private struct Span {
        var text: String
        var font: NSFont?
        var colour: NSColor?
        var paragraph: NSParagraphStyle?
        var underline: Int
        var background: NSColor?
        var rule: NSColor?
        var hasShadow: Bool
        var range: NSRange
    }

    private struct Ink {
        var count: Int
        var minRow: Int
        var maxRow: Int
    }

    private static func style(
        text: NSColor = .white,
        heading: NSColor? = nil,
        quote: NSColor? = nil,
        rule: NSColor? = nil,
        code: NSColor? = nil,
        design: RenderStyle.FontDesign = .system,
        weight: NSFont.Weight = .medium,
        shadow: Bool = false
    ) -> RenderStyle {
        RenderStyle(textColor: text, headingColor: heading, quoteColor: quote,
                    quoteRuleColor: rule, codeColor: code,
                    shadow: shadow, design: design, weight: weight)
    }

    private static func body(_ markdown: String, _ style: RenderStyle = RenderStyle()) -> NSAttributedString {
        CardRenderer.attributed(card: Card(title: "", body: markdown), style: style).body
    }

    private static func spans(_ text: NSAttributedString) -> [Span] {
        guard text.length > 0 else { return [] }
        var out: [Span] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length), options: []) { attributes, range, _ in
            out.append(Span(
                text: (text.string as NSString).substring(with: range),
                font: attributes[.font] as? NSFont,
                colour: attributes[.foregroundColor] as? NSColor,
                paragraph: attributes[.paragraphStyle] as? NSParagraphStyle,
                underline: (attributes[.underlineStyle] as? Int) ?? 0,
                background: attributes[.backgroundColor] as? NSColor,
                rule: attributes[.speakEasyQuoteRule] as? NSColor,
                hasShadow: attributes[.shadow] != nil,
                range: range
            ))
        }
        return out
    }

    /// The first span whose text starts with `prefix`.
    private static func span(_ prefix: String, in text: NSAttributedString) -> Span? {
        spans(text).first { $0.text.hasPrefix(prefix) }
    }

    private static func isBold(_ font: NSFont?) -> Bool {
        font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
    }

    private static func isItalic(_ font: NSFont?) -> Bool {
        font?.fontDescriptor.symbolicTraits.contains(.italic) ?? false
    }

    private static func same(_ lhs: NSColor?, _ rhs: NSColor) -> Bool {
        guard let lhs,
              let a = lhs.usingColorSpace(.sRGB),
              let b = rhs.usingColorSpace(.sRGB)
        else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01
            && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
            && abs(a.alphaComponent - b.alphaComponent) < 0.01
    }

    private static func makeBitmap(width: CGFloat, height: CGFloat, scale: CGFloat) -> NSBitmapImageRep? {
        let pixelsWide = max(1, Int((width * scale).rounded()))
        let pixelsHigh = max(1, Int((height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)
        return rep
    }

    /// Draw a body into a bitmap through the renderer's own `draw`, unflipped
    /// context, exactly as `png` does.
    private static func raster(
        _ rendered: RenderedCard,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat = 1,
        style renderStyle: RenderStyle = RenderStyle()
    ) -> NSBitmapImageRep? {
        guard let rep = makeBitmap(width: width, height: height, scale: scale),
              let graphics = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
        CardRenderer.draw(rendered,
                          in: CGRect(x: 0, y: 0, width: width, height: height),
                          titleRect: nil,
                          style: renderStyle,
                          context: graphics.cgContext)
        NSGraphicsContext.current = previous
        return rep
    }

    /// The pane's situation: an `isFlipped` view whose coordinates run
    /// top-down. The context is flipped before `draw` is called.
    private static func rasterFlipped(
        _ rendered: RenderedCard,
        width: CGFloat,
        height: CGFloat,
        style renderStyle: RenderStyle
    ) -> NSBitmapImageRep? {
        guard let rep = makeBitmap(width: width, height: height, scale: 1),
              let graphics = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.saveGState()
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        CardRenderer.draw(rendered,
                          in: CGRect(x: 0, y: 0, width: width, height: height),
                          titleRect: nil,
                          style: renderStyle,
                          context: context)
        NSGraphicsContext.current = previous
        context.restoreGState()
        return rep
    }

    /// A bare `CGContext` with no `NSGraphicsContext` current at all: the
    /// renderer must set one up itself and still paint top-down.
    private static func rasterBare(
        _ rendered: RenderedCard,
        width: CGFloat,
        height: CGFloat,
        style renderStyle: RenderStyle
    ) -> NSBitmapImageRep? {
        let pixelsWide = max(1, Int(width.rounded()))
        let pixelsHigh = max(1, Int(height.rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixelsWide,
                  height: pixelsHigh,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        CardRenderer.draw(rendered,
                          in: CGRect(x: 0, y: 0, width: width, height: height),
                          titleRect: nil,
                          style: renderStyle,
                          context: context)
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image)
    }

    /// Pixel rows count from the top, which is where the renderer starts
    /// drawing, so `minRow` is the top of the first line and `maxRow` the bottom
    /// of the last.
    private static func ink(_ rep: NSBitmapImageRep) -> Ink {
        var count = 0
        var minRow = Int.max
        var maxRow = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let colour = rep.colorAt(x: x, y: y) else { continue }
                if colour.alphaComponent > 0.05 {
                    count += 1
                    minRow = min(minRow, y)
                    maxRow = max(maxRow, y)
                }
            }
        }
        return Ink(count: count, minRow: minRow == .max ? -1 : minRow, maxRow: maxRow)
    }

    private static func containsStrongRed(_ rep: NSBitmapImageRep) -> Bool {
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if colour.alphaComponent > 0.5,
                   colour.redComponent > 0.6,
                   colour.greenComponent < 0.3,
                   colour.blueComponent < 0.3 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Inline subset

    private static func inlineSubset() {
        checks.suite("render — inline subset") {
            let bold = body("**b**")
            let boldSpan = span("b", in: bold)
            checks.equal("`**b**` drops its markers", bold.string, "b")
            checks.check("`**b**` is bold", isBold(boldSpan?.font))
            checks.check("`**b**` is not italic", !isItalic(boldSpan?.font))
            checks.check("`**b**` keeps the body size", boldSpan?.font?.pointSize == RenderStyle().fontSize)

            let italic = body("a *i* b")
            let italicSpan = span("i", in: italic)
            checks.check("`*i*` is italic", isItalic(italicSpan?.font))
            checks.check("`*i*` is not bold", !isBold(italicSpan?.font))
            checks.equal("`*i*` drops its markers", italic.string, "a i b")

            let both = body("***bi***")
            let bothSpan = span("bi", in: both)
            checks.equal("`***bi***` drops its markers", both.string, "bi")
            checks.check("`***bi***` is bold", isBold(bothSpan?.font))
            checks.check("`***bi***` is italic", isItalic(bothSpan?.font))

            let code = body("use `git status` now")
            let codeSpan = span("git status", in: code)
            checks.equal("code drops its backticks", code.string, "use git status now")
            checks.check("code is monospaced", codeSpan?.font?.isFixedPitch == true)
            checks.check("code keeps the style's code colour", same(codeSpan?.colour, RenderStyle().codeColor))
            checks.check("code has a background", codeSpan?.background != nil)

            let link = body("see [the notes](https://example.com/x) first")
            let linkSpan = span("the notes", in: link)
            checks.equal("a link keeps only its label", link.string, "see the notes first")
            checks.check("a link's label is underlined", linkSpan?.underline == NSUnderlineStyle.single.rawValue)
            checks.check("a link's URL is dropped", !link.string.contains("example.com"))
            checks.check("a link is not a different colour", same(linkSpan?.colour, RenderStyle().textColor))

            let plain = body("nothing to see")
            checks.check("plain text has no emphasis", spans(plain).allSatisfy { !isBold($0.font) && !isItalic($0.font) })
        }
    }

    // MARK: - Headings

    private static func headings() {
        checks.suite("render — subheads") {
            let headingColour = NSColor(srgbRed: 0.96, green: 0.72, blue: 0.18, alpha: 1)
            let custom = style(heading: headingColour)
            let text = body("intro\n\n## Second\n\n### Third", custom)

            guard let second = span("Second", in: text),
                  let third = span("Third", in: text),
                  let intro = span("intro", in: text)
            else {
                checks.check("`## ` produces a subhead run", false)
                return
            }

            checks.check("`## ` consumes the hashes", !text.string.contains("##"))
            checks.check("`## ` is the heading colour", same(second.colour, headingColour))
            checks.check("`## ` is smaller than the body", (second.font?.pointSize ?? 0) < RenderStyle().fontSize)
            checks.check("`## ` is not body text", second.paragraph !== intro.paragraph)
            checks.check("`## ` sits tighter above than below",
                         (second.paragraph?.paragraphSpacingBefore ?? 0) < (second.paragraph?.paragraphSpacing ?? 0))
            checks.check("`## ` is separated from the text above it",
                         (second.paragraph?.paragraphSpacingBefore ?? 0) > 0)
            checks.check("`### ` is smaller than `## `",
                         (third.font?.pointSize ?? 0) < (second.font?.pointSize ?? 0))
            checks.check("`### ` is the heading colour", same(third.colour, headingColour))

            // A `# ` line that is not first is a subhead, not a title: the model
            // only takes the first `# ` line, and `FORMAT.md` rule 3 says the
            // rest stay in the body.
            let bodyHash = body("first line\n# Later heading")
            let later = span("Later heading", in: bodyHash)
            checks.check("a `# ` line in the body is a subhead", !bodyHash.string.contains("#"))
            checks.check("a `# ` body subhead is smaller than the body",
                         (later?.font?.pointSize ?? 99) < RenderStyle().fontSize)

            // Four hashes are not in the subset.
            let four = body("#### Not a heading")
            checks.equal("`#### ` stays literal", four.string, "#### Not a heading")
            checks.check("`#### ` is body-sized",
                         four.length > 0 && spans(four).allSatisfy { $0.font?.pointSize == RenderStyle().fontSize })
        }
    }

    // MARK: - Lists

    private static func lists() {
        checks.suite("render — lists") {
            let renderStyle = RenderStyle()
            let text = body("- one\n  - nested\n1. first\n- star\n\n* also a bullet", renderStyle)

            guard let outer = span("•\tone", in: text),
                  let nested = span("•\tnested", in: text),
                  let ordered = span("1.\tfirst", in: text)
            else {
                checks.check("list items get a marker", false)
                return
            }

            checks.check("`- ` becomes a bullet", outer.text.hasPrefix("•\t"))
            checks.check("`* ` with a space is also a bullet", text.string.contains("•\talso a bullet"))
            checks.check("`1. ` keeps its number", ordered.text.hasPrefix("1.\t"))
            checks.equal("a bullet's marker tab is a tab",
                         outer.text.contains("\t"), true)

            checks.check("a level-0 item starts at the body edge",
                         (outer.paragraph?.firstLineHeadIndent ?? -1) == 0)
            checks.check("a wrapped list item hangs under its text",
                         (outer.paragraph?.headIndent ?? 0) > (outer.paragraph?.firstLineHeadIndent ?? 0))
            checks.close("the hang matches the tab stop",
                         Double(outer.paragraph?.tabStops.first?.location ?? -1),
                         Double(outer.paragraph?.headIndent ?? 0))
            checks.check("an ordered item hangs under its text too",
                         (ordered.paragraph?.headIndent ?? 0) > (ordered.paragraph?.firstLineHeadIndent ?? 0))

            let step = renderStyle.fontSize * renderStyle.listIndent
            checks.close("nesting indents by one consistent step",
                         Double((nested.paragraph?.firstLineHeadIndent ?? 0) - (outer.paragraph?.firstLineHeadIndent ?? 0)),
                         Double(step), tolerance: 0.01)
            checks.check("a nested item is indented from the body edge",
                         (nested.paragraph?.firstLineHeadIndent ?? 0) > 0)
            checks.close("nested items keep the same hang",
                         Double((nested.paragraph?.headIndent ?? 0) - (nested.paragraph?.firstLineHeadIndent ?? 0)),
                         Double((outer.paragraph?.headIndent ?? 0) - (outer.paragraph?.firstLineHeadIndent ?? 0)),
                         tolerance: 0.01)
            checks.check("list items are tighter than paragraphs",
                         (outer.paragraph?.paragraphSpacing ?? 1) < renderStyle.paragraphSpacingPoints)

            // An asterisk with no space is emphasis, not a bullet.
            let emphasis = body("**bold** and *italic*")
            checks.check("`*` without a space is not a bullet", !emphasis.string.contains("•"))
        }
    }

    // MARK: - Quotes

    private static func quotes() {
        checks.suite("render — quotes") {
            let quoteColour = NSColor(srgbRed: 0.6, green: 0.8, blue: 0.9, alpha: 0.8)
            let ruleColour = NSColor(srgbRed: 0.9, green: 0.5, blue: 0.2, alpha: 0.6)
            let custom = style(quote: quoteColour, rule: ruleColour)
            let text = body("> quoted line one\n> quoted line two", custom)

            guard let quote = span("quoted line one", in: text) else {
                checks.check("`> ` produces a quote run", false)
                return
            }

            checks.check("`> ` consumes the marker", !text.string.contains(">"))
            checks.check("a quote is inset",
                         (quote.paragraph?.firstLineHeadIndent ?? 0) == RenderStyle().fontSize * RenderStyle().quoteIndent)
            checks.check("a quote is dimmed", same(quote.colour, quoteColour))
            checks.check("a quote is not the body colour", !same(quote.colour, RenderStyle().textColor))
            checks.check("a quote carries a left rule", quote.rule != nil)
            checks.check("the rule uses the style's colour", same(quote.rule, ruleColour))
            checks.check("consecutive quote lines share one paragraph",
                         text.string.contains("\u{2028}"))

            // The rule covers every line of the block, not just the first.
            let ruleSpans = spans(text).filter { $0.rule != nil }
            let ruleCoverage = ruleSpans.reduce(0) { $0 + $1.range.length }
            checks.check("the rule spans the whole quote block", ruleCoverage >= text.length - 1)

            // A quote is not a list.
            let bullet = body("> - not a list")
            checks.check("`> - ` is quoted text, not a bullet", !bullet.string.contains("•"))
        }
    }

    // MARK: - Paragraphs

    private static func paragraphs() {
        checks.suite("render — paragraphs") {
            let renderStyle = RenderStyle()
            let adjacent = body("one\ntwo", renderStyle)
            checks.check("consecutive lines are one tight block", adjacent.string.contains("\u{2028}"))

            let broken = body("one\n\ntwo", renderStyle)
            checks.equal("a blank line terminates the paragraph", broken.string, "one\n\ntwo")
            checks.check("the two sides of a blank line are separate paragraphs",
                         spans(broken).count >= 2)

            let short = CardRenderer.measure(card: Card(body: "one\ntwo"), width: 300,
                                            availableHeight: 9999, style: renderStyle)
            let withBreak = CardRenderer.measure(card: Card(body: "one\n\ntwo"), width: 300,
                                                availableHeight: 9999, style: renderStyle)
            checks.check("a blank line is real vertical space",
                         withBreak.bodySize.height > short.bodySize.height)
            checks.close("a blank line costs about one line",
                         Double(withBreak.bodySize.height - short.bodySize.height),
                         Double(renderStyle.fontSize), tolerance: Double(renderStyle.fontSize))

            let twice = CardRenderer.measure(card: Card(body: "one\n\n\ntwo"), width: 300,
                                            availableHeight: 9999, style: renderStyle)
            checks.check("two blank lines are taller than one",
                         twice.bodySize.height > withBreak.bodySize.height)

            let leading = CardRenderer.measure(card: Card(body: "\n\ntext"), width: 300,
                                               availableHeight: 9999, style: renderStyle)
            let plain = CardRenderer.measure(card: Card(body: "text"), width: 300,
                                             availableHeight: 9999, style: renderStyle)
            checks.check("leading blank lines are dropped", leading.bodySize == plain.bodySize)

            let trailing = CardRenderer.measure(card: Card(body: "text\n\n"), width: 300,
                                                availableHeight: 9999, style: renderStyle)
            checks.check("trailing blank lines are dropped", trailing.bodySize == plain.bodySize)
        }
    }

    // MARK: - v1 regressions

    private static func regressions() {
        checks.suite("render — v1 regressions") {
            let snake = body("call _snake_case_ and keep it")
            checks.equal("`_snake_case_` is not emphasis", snake.string, "call _snake_case_ and keep it")
            checks.check("`_snake_case_` has no italic",
                         spans(snake).allSatisfy { !isItalic($0.font) })
            checks.check("`_snake_case_` has no bold",
                         spans(snake).allSatisfy { !isBold($0.font) })

            let doubleUnder = body("__not bold__")
            checks.equal("`__x__` is literal", doubleUnder.string, "__not bold__")
            checks.check("`__x__` is not bold", spans(doubleUnder).allSatisfy { !isBold($0.font) })

            let boldItalic = body("***x***")
            checks.equal("`***x***` is one styled word", boldItalic.string, "x")
            checks.check("`***x***` is bold", isBold(span("x", in: boldItalic)?.font))
            checks.check("`***x***` is italic", isItalic(span("x", in: boldItalic)?.font))

            let unbalancedBold = body("**oops and the rest of the line")
            checks.equal("an unclosed `**` does not swallow the line", unbalancedBold.string,
                         "**oops and the rest of the line")
            checks.check("an unclosed `**` is not bold", spans(unbalancedBold).allSatisfy { !isBold($0.font) })

            let unbalancedItalic = body("*oops")
            checks.equal("an unclosed `*` is literal", unbalancedItalic.string, "*oops")

            let unclosedCode = body("a `tick starts code")
            checks.equal("an unclosed backtick is literal", unclosedCode.string, "a `tick starts code")
            checks.check("an unclosed backtick does not become code",
                         spans(unclosedCode).allSatisfy { $0.font?.isFixedPitch != true })

            let brokenLink = body("[label](")
            checks.equal("a broken link is literal", brokenLink.string, "[label](")
            let spacedLink = body("[label](not a url)")
            checks.equal("a link destination with spaces is literal", spacedLink.string,
                         "[label](not a url)")

            let rule = body("---")
            checks.equal("`---` is never a rule", rule.string, "---")
            checks.check("`---` is body text", spans(rule).allSatisfy { $0.font?.pointSize == RenderStyle().fontSize })

            let strike = body("~~struck~~")
            checks.equal("`~~` is not in the subset", strike.string, "~~struck~~")

            let html = body("<b>not bold</b>")
            checks.equal("raw HTML stays literal", html.string, "<b>not bold</b>")
            checks.check("raw HTML does not become bold", spans(html).allSatisfy { !isBold($0.font) })

            // Emphasis inside a link label still works, and the URL still goes.
            let nested = body("*[label](https://x.example)*")
            checks.equal("emphasis around a link label", nested.string, "label")
            checks.check("a link inside emphasis keeps its underline",
                         span("label", in: nested)?.underline == NSUnderlineStyle.single.rawValue)
            checks.check("a link inside emphasis keeps its italic",
                         isItalic(span("label", in: nested)?.font))
        }
    }

    // MARK: - Style plumbing

    private static func stylePlumbing() {
        checks.suite("render — style plumbing") {
            let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            let redStyle = style(text: red)

            let plain = body("plain", redStyle)
            checks.check("body text uses the style's colour", same(span("plain", in: plain)?.colour, red))
            checks.check("nothing is forced to white",
                         spans(plain).allSatisfy { !same($0.colour, .white) })

            let inherited = body("## Sub", redStyle)
            checks.check("a heading inherits the text colour when none is set",
                         same(span("Sub", in: inherited)?.colour, red))

            let orange = NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)
            let split = body("## Sub", style(text: red, heading: orange))
            checks.check("an explicit heading colour wins", same(span("Sub", in: split)?.colour, orange))

            let title = CardRenderer.attributed(card: Card(title: "Title", body: ""), style: redStyle).title
            checks.check("the title uses the style's colour", same(title?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, red))
            checks.check("the title is semibold", isBold(title?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont))

            checks.check("shadow is off by default", !(spans(body("x"))).contains { $0.hasShadow })
            let shadowed = style(text: red, shadow: true)
            checks.check("shadow reaches every run",
                         spans(body("x\n\n## y", shadowed)).allSatisfy { $0.hasShadow })

            checks.check("no title for a card without one",
                         CardRenderer.attributed(card: Card(title: "   ", body: "x"), style: RenderStyle()).title == nil)

            let folded = CardRenderer.attributed(card: Card(title: "one\ntwo", body: ""), style: RenderStyle()).title
            checks.equal("a newline in a title is folded, not drawn", folded?.string, "one two")

            let serif = style(design: .serif)
            checks.check("the serif design reaches the body font",
                         serif.bodyFont().fontName != RenderStyle().bodyFont().fontName)
            checks.check("the monospaced design is fixed pitch", style(design: .monospaced).bodyFont().isFixedPitch)

            let regular = style(weight: .regular)
            checks.check("`**b**` is still bold at regular weight", isBold(regular.boldFont()))
            checks.check("`*i*` is still italic at regular weight", isItalic(regular.italicFont()))
        }
    }

    // MARK: - Measurement

    private static func measurement() {
        checks.suite("render — measurement") {
            let renderStyle = RenderStyle()
            let lines = Array(repeating: "a line of notes", count: 6).joined(separator: "\n")
            let one = CardRenderer.measure(card: Card(body: "a line of notes"), width: 400,
                                           availableHeight: 9999, style: renderStyle)
            let many = CardRenderer.measure(card: Card(body: lines), width: 400,
                                            availableHeight: 9999, style: renderStyle)
            checks.check("more lines measure taller", many.bodySize.height > one.bodySize.height)
            // Five line gaps carry `lineSpacing` as well as the line height, so
            // the ratio lands just under seven, never six exactly.
            let ratio = many.bodySize.height / one.bodySize.height
            checks.check("six lines measure between six and seven line-heights",
                         ratio > 6 && ratio < 7)

            let card = Card(title: "", body: String(repeating: "notes about the demo ", count: 12))
            let measured = CardRenderer.measure(card: card, width: 400,
                                                availableHeight: .greatestFiniteMagnitude, style: renderStyle)
            checks.check("measure reports a real height", measured.bodySize.height > 0)
            checks.close("body width is the requested width", Double(measured.bodySize.width), 400)
            checks.check("a card that fits does not overflow", !measured.overflow)
            checks.check("a card with an unlimited budget does not overflow",
                         !CardRenderer.measure(card: card, width: 400,
                                               availableHeight: .greatestFiniteMagnitude,
                                               style: renderStyle).overflow)
            checks.check("a budget exactly the measured height fits",
                         !CardRenderer.measure(card: card, width: 400,
                                               availableHeight: measured.bodySize.height,
                                               style: renderStyle).overflow)
            checks.check("a budget one line short overflows",
                         CardRenderer.measure(card: card, width: 400,
                                              availableHeight: measured.bodySize.height - renderStyle.fontSize,
                                              style: renderStyle).overflow)
            checks.check("the same card at half the width overflows",
                         CardRenderer.measure(card: card, width: 200,
                                              availableHeight: measured.bodySize.height,
                                              style: renderStyle).overflow)

            let again = CardRenderer.measure(card: card, width: 400,
                                             availableHeight: .greatestFiniteMagnitude, style: renderStyle)
            checks.equal("measurement is stable across calls", again.bodySize, measured.bodySize)
            checks.equal("overflow is stable across calls", again.overflow, measured.overflow)
            checks.check("the attributed strings are stable across calls",
                         again.body.isEqual(to: measured.body))

            let empty = CardRenderer.measure(card: Card(), width: 400,
                                             availableHeight: 100, style: renderStyle)
            checks.equal("an empty card measures zero height", empty.bodySize.height, 0)
            checks.check("an empty card does not overflow", !empty.overflow)
            checks.check("an empty card has no title", empty.title == nil)

            let blank = CardRenderer.measure(card: Card(title: "", body: "\n \n"), width: 400,
                                             availableHeight: 100, style: renderStyle)
            checks.equal("a whitespace-only body measures zero height", blank.bodySize.height, 0)
        }
    }

    // MARK: - Draw/measure agreement

    private static func drawing() {
        checks.suite("render — draw agrees with measure") {
            let renderStyle = RenderStyle()
            let card = Card(title: "", body: "gypsy jumble hops quietly\nthe quick brown fox jumps")
            let measured = CardRenderer.measure(card: card, width: 300,
                                                availableHeight: .greatestFiniteMagnitude,
                                                style: renderStyle)
            let height = measured.bodySize.height
            checks.check("the measured height is a whole number of points",
                         height > 0 && height == height.rounded())

            guard let exact = raster(measured, width: 300, height: height, style: renderStyle),
                  let taller = raster(measured, width: 300, height: height + 40, style: renderStyle),
                  let clipped = raster(measured, width: 300, height: height / 2, style: renderStyle)
            else {
                checks.check("the renderer draws into a bitmap", false)
                return
            }

            let exactInk = ink(exact)
            let tallInk = ink(taller)
            let clippedInk = ink(clipped)

            checks.check("drawing at the measured height produces ink", exactInk.count > 0)
            checks.equal("nothing is clipped at the measured height", exactInk.count, tallInk.count)
            checks.equal("the last line's bottom is identical at both heights",
                         exactInk.maxRow, tallInk.maxRow)
            checks.check("the last glyph's bottom is inside the measured rect",
                         exactInk.maxRow >= 0 && exactInk.maxRow < Int(height))
            checks.check("the last glyph has a real descender below the baseline",
                         exactInk.maxRow > Int(height) - 8)
            checks.check("a too-short rect clips the overflow",
                         clippedInk.count < exactInk.count)
            checks.check("a too-short rect keeps the top of the text",
                         clippedInk.minRow == exactInk.minRow)

            // The pane draws in a flipped view. If the flip were mishandled the
            // text would start at the bottom of the bitmap instead of the top.
            guard let flipped = rasterFlipped(measured, width: 300, height: height,
                                              style: renderStyle)
            else {
                checks.check("the renderer draws into a flipped view", false)
                return
            }
            let flippedInk = ink(flipped)
            checks.check("a flipped view still draws text", flippedInk.count > 0)
            checks.equal("a flipped view draws the same ink as an unflipped one",
                         flippedInk.count, exactInk.count)
            checks.equal("a flipped view puts the first line at the top",
                         flippedInk.minRow, exactInk.minRow)
            checks.check("a flipped view draws from the top of its rect", flippedInk.minRow <= 5)

            // No ambient NSGraphicsContext: the pane always has one, but the
            // renderer should not depend on it being there.
            if let bare = rasterBare(measured, width: 300, height: height, style: renderStyle) {
                let bareInk = ink(bare)
                checks.check("draw works with no ambient graphics context", bareInk.count > 0)
                checks.check("a bare context still draws from the top", bareInk.minRow <= 5)
            } else {
                checks.check("draw works with no ambient graphics context", false)
            }

            // Colour must come from the style, never from a hard-coded white.
            let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            let redRendered = CardRenderer.measure(card: Card(body: "red alert"), width: 200,
                                                   availableHeight: 100, style: style(text: red))
            if let rep = raster(redRendered, width: 200, height: 60, style: style(text: red)) {
                checks.check("the drawn text is the style's colour", containsStrongRed(rep))
            } else {
                checks.check("the drawn text is the style's colour", false)
            }

            let whiteRendered = CardRenderer.measure(card: Card(body: "red alert"), width: 200,
                                                     availableHeight: 100, style: RenderStyle())
            if let rep = raster(whiteRendered, width: 200, height: 60, style: RenderStyle()) {
                checks.check("a white style is not drawn red", !containsStrongRed(rep))
            } else {
                checks.check("a white style is not drawn red", false)
            }
        }
    }

    // MARK: - PNG previews

    private static func previews() {
        checks.suite("render — PNG preview") {
            let renderStyle = RenderStyle()
            let card = Card(title: "Cash application", body: "- invoice arrives\n- **agent** extracts\n\n> confidence under 0.8")

            guard let data = try? CardRenderer.png(card: card, width: 320, height: 180,
                                                   scale: 2, style: renderStyle) else {
                checks.check("png() produces data", false)
                return
            }
            checks.check("png() produces a non-empty file", !data.isEmpty)
            checks.check("png() produces a real PNG", data.starts(with: [0x89, 0x50, 0x4E, 0x47]))

            let rep = NSBitmapImageRep(data: data)
            checks.equal("png width is width × scale in pixels", rep?.pixelsWide, 640)
            checks.equal("png height is height × scale in pixels", rep?.pixelsHigh, 360)
            checks.close("png point size is the requested size", Double(rep?.size.width ?? 0), 320)

            let again = try? CardRenderer.png(card: card, width: 320, height: 180,
                                              scale: 2, style: renderStyle)
            checks.check("png() is deterministic", again == data)

            let scale1 = try? CardRenderer.png(card: card, width: 320, height: 180,
                                               scale: 1, style: renderStyle)
            let rep1 = scale1.flatMap { NSBitmapImageRep(data: $0) }
            checks.equal("scale 1 is the point size in pixels", rep1?.pixelsWide, 320)
            checks.check("scale 1 and scale 2 are different files", scale1 != data)

            if let rep = rep {
                let stats = ink(rep)
                checks.check("the preview has ink", stats.count > 0)
            }

            // The title is part of the preview, so a title-only card still draws.
            let titleOnly = try? CardRenderer.png(card: Card(title: "Only a title", body: ""),
                                                  width: 240, height: 80, scale: 1,
                                                  style: renderStyle)
            if let titleOnly, let rep = NSBitmapImageRep(data: titleOnly) {
                checks.check("the preview draws the title", ink(rep).count > 0)
            } else {
                checks.check("the preview draws the title", false)
            }

            let empty = try? CardRenderer.png(card: Card(), width: 240, height: 80, scale: 1,
                                              style: renderStyle)
            if let empty, let rep = NSBitmapImageRep(data: empty) {
                checks.check("an empty card's preview is blank", ink(rep).count == 0)
            } else {
                checks.check("an empty card's preview is blank", false)
            }

            // Overflow in the preview is clipped, not scaled.
            let longCard = Card(title: "", body: String(repeating: "a long line of notes\n", count: 20))
            let short = try? CardRenderer.png(card: longCard, width: 240, height: 80, scale: 1,
                                              style: renderStyle)
            let tall = try? CardRenderer.png(card: longCard, width: 240, height: 400, scale: 1,
                                             style: renderStyle)
            if let short, let tall,
               let shortRep = NSBitmapImageRep(data: short),
               let tallRep = NSBitmapImageRep(data: tall) {
                checks.check("a preview smaller than the card is clipped",
                             ink(shortRep).count < ink(tallRep).count)
            } else {
                checks.check("a preview smaller than the card is clipped", false)
            }
        }
    }

    // MARK: - Unicode

    private static func unicode() {
        checks.suite("render — unicode and long words") {
            let renderStyle = RenderStyle()
            let emoji = Card(title: "🎤 Sound check", body: "🎤 Sound check **ok**\n🎸 and a guitar")
            let emojiMeasured = CardRenderer.measure(card: emoji, width: 300,
                                                     availableHeight: 9999, style: renderStyle)
            checks.check("emoji measure with a real height", emojiMeasured.bodySize.height > 0)
            checks.check("emoji survive into the body", emojiMeasured.body.string.contains("🎤"))

            let cjk = Card(title: "", body: "今日のトーク\n要点は三つあります\n**強調**もできます")
            let cjkMeasured = CardRenderer.measure(card: cjk, width: 240,
                                                   availableHeight: 9999, style: renderStyle)
            checks.check("CJK measures with a real height", cjkMeasured.bodySize.height > 0)
            checks.check("CJK emphasis is styled", spans(cjkMeasured.body).contains { isBold($0.font) })

            let url = "https://example.com/" + String(repeating: "verylongsegment", count: 12)
            let urlCard = Card(title: "", body: url)
            let wide = CardRenderer.measure(card: urlCard, width: 400,
                                            availableHeight: 9999, style: renderStyle)
            let narrow = CardRenderer.measure(card: urlCard, width: 120,
                                              availableHeight: 9999, style: renderStyle)
            checks.check("an unbroken URL does not measure as zero height", wide.bodySize.height > 0)
            checks.check("an unbroken URL still measures when narrow", narrow.bodySize.height > 0)
            checks.check("an unbroken URL is not silently dropped", wide.body.string.contains("https://"))
            checks.check("an unbroken URL survives drawing",
                         (try? CardRenderer.png(card: urlCard, width: 120, height: 60, scale: 1,
                                                style: renderStyle)) != nil)

            let zeroWidth = CardRenderer.measure(card: cjk, width: 0,
                                                 availableHeight: 10, style: renderStyle)
            checks.check("a zero width does not crash or report a negative size",
                         zeroWidth.bodySize.width >= 1 && zeroWidth.bodySize.height > 0)
        }
    }
}
