import AppKit
import SpeakEasyModel

/// The typographic inputs a card is rendered with. Deliberately small: if a
/// value changes how text looks on the pane, it belongs here.
public struct RenderStyle: Equatable {
    public var fontSize: CGFloat
    public var minFontSize: CGFloat
    public var lineSpacing: CGFloat      // multiple of fontSize
    public var paragraphSpacing: CGFloat // multiple of fontSize
    public var textColor: NSColor
    public var headingColor: NSColor
    public var design: FontDesign
    public var weight: NSFont.Weight

    public init(
        fontSize: CGFloat = 17,
        minFontSize: CGFloat = 11,
        lineSpacing: CGFloat = 0.16,
        paragraphSpacing: CGFloat = 0.26,
        textColor: NSColor = .white,
        headingColor: NSColor = .white,
        design: FontDesign = .system,
        weight: NSFont.Weight = .medium
    ) {
        self.fontSize = fontSize
        self.minFontSize = minFontSize
        self.lineSpacing = lineSpacing
        self.paragraphSpacing = paragraphSpacing
        self.textColor = textColor
        self.headingColor = headingColor
        self.design = design
        self.weight = weight
    }

    public enum FontDesign: String, CaseIterable, Sendable {
        case system, rounded, monospaced, serif
    }
}
