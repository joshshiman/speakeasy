import AppKit
import SpeakEasyModel

/// The typographic inputs a card is rendered with. Deliberately small: if a
/// value changes how text looks on the pane, it belongs here.
///
/// Every colour, size and offset the renderer uses comes from this struct.
/// Nothing in `CardRenderer` hard-codes white — v1 forced `theme.text = .white`
/// at render time (`Pane.swift:876-878`), which is why the Contrast panel
/// measured colours that never reached the screen. Here the default *is* white,
/// because the pane draws on dark glass, but it is a default the caller can
/// replace; the renderer only ever reads `style.textColor`.
public struct RenderStyle: Equatable {
    // MARK: Type

    public var fontSize: CGFloat
    /// Floor for the pane's auto-fit loop. The renderer never shrinks text on
    /// its own; this is here so the pane and the renderer agree on the scale.
    public var minFontSize: CGFloat
    /// Title size as a multiple of `fontSize`.
    public var titleScale: CGFloat
    /// Subhead sizes. `## ` is `subheadRatio`, `### ` a touch smaller, and a
    /// `# ` line in the body sizes between the title and `## `.
    public var subheadRatio: CGFloat
    /// Code size as a multiple of `fontSize`.
    public var codeScale: CGFloat

    /// Multiple of `fontSize`.
    public var lineSpacing: CGFloat
    /// Multiple of `fontSize`.
    public var paragraphSpacing: CGFloat
    /// Indent per list nesting level, as a multiple of `fontSize`.
    public var listIndent: CGFloat
    /// Quote inset from the body edge, as a multiple of `fontSize`.
    public var quoteIndent: CGFloat

    // MARK: Colour

    public var textColor: NSColor
    /// Subheads. Defaults to `textColor`, so a contrast pass only has to move
    /// one colour for everything but quotes.
    public var headingColor: NSColor
    /// Quote body: dimmed, but derived from `textColor` by default.
    public var quoteColor: NSColor
    public var quoteRuleColor: NSColor
    public var codeColor: NSColor
    public var codeBackground: NSColor

    // MARK: Shadow

    /// A slight shadow on glass or blur, off on an opaque background.
    public var shadow: Bool
    public var shadowColor: NSColor
    public var shadowBlur: CGFloat
    public var shadowOffset: CGSize

    // MARK: Faces

    public var design: FontDesign
    public var weight: NSFont.Weight

    public init(
        fontSize: CGFloat = 17,
        minFontSize: CGFloat = 11,
        lineSpacing: CGFloat = 0.16,
        paragraphSpacing: CGFloat = 0.26,
        textColor: NSColor = .white,
        headingColor: NSColor? = nil,
        quoteColor: NSColor? = nil,
        quoteRuleColor: NSColor? = nil,
        codeColor: NSColor? = nil,
        codeBackground: NSColor? = nil,
        shadow: Bool = false,
        design: FontDesign = .system,
        weight: NSFont.Weight = .medium
    ) {
        self.fontSize = fontSize
        self.minFontSize = minFontSize
        self.lineSpacing = lineSpacing
        self.paragraphSpacing = paragraphSpacing
        self.textColor = textColor
        // Everything below is derived from `textColor` unless the caller says
        // otherwise. That is what makes the Contrast feature reach the screen.
        self.headingColor = headingColor ?? textColor
        self.quoteColor = quoteColor ?? textColor.withAlphaComponent(0.72)
        self.quoteRuleColor = quoteRuleColor ?? textColor.withAlphaComponent(0.38)
        self.codeColor = codeColor ?? textColor
        self.codeBackground = codeBackground ?? textColor.withAlphaComponent(0.13)
        self.shadow = shadow
        self.shadowColor = NSColor.black.withAlphaComponent(0.85)
        self.shadowBlur = 4
        self.shadowOffset = CGSize(width: 0, height: -1)
        self.design = design
        self.weight = weight
        self.titleScale = 1
        self.subheadRatio = 0.86
        self.codeScale = 0.94
        self.listIndent = 1.45
        self.quoteIndent = 0.9
    }

    public enum FontDesign: String, CaseIterable, Sendable {
        case system, rounded, monospaced, serif
    }

    // MARK: - Derived metrics

    public var lineSpacingPoints: CGFloat { fontSize * lineSpacing }
    public var paragraphSpacingPoints: CGFloat { fontSize * paragraphSpacing }

    /// Semibold for `**b**`, as the subset table says. A style that is already
    /// semibold or heavier goes one step up so emphasis still reads as emphasis.
    public var emphasisWeight: NSFont.Weight {
        weight.rawValue >= NSFont.Weight.semibold.rawValue ? .bold : .semibold
    }

    public func subheadSize(level: Int) -> CGFloat {
        let factor: CGFloat
        switch level {
        case 1: factor = 0.96
        case 2: factor = subheadRatio
        default: factor = subheadRatio * 0.92
        }
        return (fontSize * factor).rounded(.toNearestOrEven)
    }

    // MARK: - Fonts

    /// The plain body face, honouring `design` and `weight`.
    public func bodyFont(size: CGFloat? = nil) -> NSFont {
        face(size: size ?? fontSize, weight: weight)
    }

    public func boldFont(size: CGFloat? = nil) -> NSFont {
        face(size: size ?? fontSize, weight: emphasisWeight)
    }

    public func italicFont(size: CGFloat? = nil) -> NSFont {
        italicised(face(size: size ?? fontSize, weight: weight))
    }

    public func boldItalicFont(size: CGFloat? = nil) -> NSFont {
        italicised(face(size: size ?? fontSize, weight: emphasisWeight))
    }

    /// The title face. The pane may pass its own auto-fitted size.
    public func titleFont(size: CGFloat? = nil) -> NSFont {
        face(size: (size ?? fontSize) * titleScale, weight: emphasisWeight)
    }

    public func subheadFont(level: Int) -> NSFont {
        face(size: subheadSize(level: level), weight: emphasisWeight)
    }

    /// Code is always monospaced; the design does not apply.
    public func codeFont(size: CGFloat? = nil) -> NSFont {
        let point = (size ?? fontSize) * codeScale
        let codeWeight: NSFont.Weight =
            weight.rawValue >= NSFont.Weight.semibold.rawValue ? .medium : .regular
        return NSFont.monospacedSystemFont(ofSize: point, weight: codeWeight)
    }

    /// Height of one line of text in `font`, the number `PaneLayout.arrangement`
    /// wants for the title row (v1 used `ceil(ascender - descender)`).
    public static func textHeight(of font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender)
    }

    public func textShadow() -> NSShadow? {
        guard shadow else { return nil }
        let value = NSShadow()
        value.shadowColor = shadowColor
        value.shadowBlurRadius = shadowBlur
        value.shadowOffset = NSSize(width: shadowOffset.width, height: shadowOffset.height)
        return value
    }

    // MARK: - Private

    private func face(size: CGFloat, weight faceWeight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: faceWeight)
        let target: NSFontDescriptor.SystemDesign
        switch design {
        case .system: return base
        case .rounded: target = .rounded
        case .serif: target = .serif
        case .monospaced: target = .monospaced
        }
        guard let descriptor = base.fontDescriptor.withDesign(target),
              let designed = NSFont(descriptor: descriptor, size: size)
        else { return base }
        return designed
    }

    private func italicised(_ font: NSFont) -> NSFont {
        let converted = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        if converted.fontDescriptor.symbolicTraits.contains(.italic) { return converted }
        let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
