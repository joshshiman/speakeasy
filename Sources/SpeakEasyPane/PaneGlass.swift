import AppKit
import CoreGraphics

/// The pane's background surface: blur, tint, and the specular that makes it
/// read as glass rather than as a dark rectangle.
///
/// The glass fixes from DESIGN-FLOW live here, and nothing else does:
///
///  * **No scrim.** v1 filled the silhouette with 18% black *above* the text
///    (`Pane.swift:316`, drawn at `:497`). There is no fill above the text here;
///    the only thing over the material is the tint, and the tint is under the
///    content.
///  * **Opacity is the tint's alpha.** v1 set `window.alphaValue = theme.opacity`
///    (`:884`), which fades the material *and* the text together and flattens
///    the glass. Here the appearance's opacity is multiplied into the tint's own
///    alpha once, in `PaneAppearance.effectiveTint`, and no window ever gets an
///    `alphaValue`.
///  * **A tint that leaves the blur visible.** The first cut of this file used a
///    near-black tint at 0.78 alpha with `opacity: 0.94` folded in: 0.73 black
///    over the whole pane, i.e. the 18% scrim again at four times the strength.
///    It measured as a solid slab and looked like one. A dark glass tint belongs
///    around 0.2–0.3; the default is 0.24 and `opacity` starts at 1.0 so it is a
///    control rather than a second, silent darkening.
///  * **Real Liquid Glass where it exists.** macOS 26 has `NSGlassEffectView`,
///    which refracts what is behind the window instead of only blurring it. It
///    is used when available and `NSVisualEffectView` is the fallback; the pane
///    still targets macOS 12.
///  * **Corner radius matches the silhouette.** v1 forced `cornerRadius = 0`
///    on the material (`:514-528`) and relied on a mask. The surface is rounded
///    here too, in continuous-corner style, and the notch mask is still applied
///    one level up in `PaneController` — the radius gives the surface its own
///    clipped edge, the mask gives the silhouette its bite. When the silhouette
///    is square-topped (flush with a notched display's top edge), the controller
///    passes a radius of 0, because 0 *is* the silhouette there.
final class PaneGlassView: NSView {

    /// The blur. `NSGlassEffectView` on macOS 26+, `NSVisualEffectView` below.
    private let material = PaneGlassView.makeMaterial()

    /// The tint. The single place the pane's opacity reaches the screen.
    private let tintView = NSView()

    /// The specular: a 1px inner highlight at the top edge that fades out over
    /// the first 40% of the pane, plus a 1px shade at the bottom. Flat blur
    /// never looks like glass; a lit edge does.
    private let specular = CAGradientLayer()
    private let bottomShade = NSView()

    /// `.material` is the blurred glass; `.tint` is a plain translucent fill
    /// for people who do not want the desktop smeared behind their notes.
    var usesMaterial = true {
        didSet { material.isHidden = !usesMaterial }
    }

    var tint: NSColor = .clear {
        didSet {
            tintView.layer?.backgroundColor = tint.cgColor
            // On macOS 26 the tint belongs *inside* the glass, not on top of it.
            // `NSGlassEffectView.tintColor` lets the system composite the colour
            // into the material, so the refraction survives; a translucent view
            // above it is only ever a film.
            if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
                glass.tintColor = tint
            }
        }
    }

    /// True when the system draws the glass itself.
    ///
    /// When it does, none of our surface layers should be added: the system
    /// supplies its own tint and its own specular highlights, and a hand-drawn
    /// highlight on top of a real one reads as a seam.
    private var usesNativeGlass: Bool {
        if #available(macOS 26.0, *) { return material is NSGlassEffectView }
        return false
    }

    var radius: CGFloat = 22 {
        didSet {
            guard radius != oldValue else { return }
            applyRadius()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = true

        material.autoresizingMask = [.width, .height]
        material.wantsLayer = true
        addSubview(material)

        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]
        addSubview(tintView)

        bottomShade.wantsLayer = true
        bottomShade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.10).cgColor
        addSubview(bottomShade)

        // The gradient lives on this view's layer, above the tint, because it is
        // a property of the surface, not of a subview that could be reordered.
        specular.colors = [
            NSColor.white.withAlphaComponent(0.30).cgColor,
            NSColor.white.withAlphaComponent(0.08).cgColor,
            NSColor.white.withAlphaComponent(0).cgColor,
        ]
        specular.locations = [0, 0.03, 1]
        specular.startPoint = CGPoint(x: 0.5, y: 1)
        specular.endPoint = CGPoint(x: 0.5, y: 0)
        // A gradient layer animates its frame on every resize by default, which
        // shows up as a bright band sliding around during a drag.
        specular.actions = [
            "frame": NSNull(), "bounds": NSNull(), "position": NSNull(),
            "colors": NSNull(), "locations": NSNull(), "startPoint": NSNull(),
            "endPoint": NSNull(),
        ]
        layer?.addSublayer(specular)

        // Real Liquid Glass already has its tint and its highlights. Layering
        // ours over it would flatten the refraction back into a slab, which is
        // the exact complaint this file exists to fix.
        if usesNativeGlass {
            tintView.isHidden = true
            bottomShade.isHidden = true
            specular.isHidden = true
        }

        applyRadius()
    }

    required init?(coder: NSCoder) { fatalError("PaneGlassView is built in code") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        material.frame = bounds
        tintView.frame = bounds
        bottomShade.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        // The top 40% of the pane; inside it the gradient fades from the
        // highlight to nothing, so the fade always ends at the same fraction of
        // the pane no matter how tall it is.
        specular.frame = NSRect(
            x: 0,
            y: bounds.height * 0.6,
            width: bounds.width,
            height: bounds.height * 0.4
        )
    }

    // MARK: - Diagnostics

    /// What the blur actually is. Printed by the demo, because "it looks
    /// opaque" is a question about this view and the numbers below it.
    var materialDescription: String {
        if #available(macOS 26.0, *), material is NSGlassEffectView {
            return "NSGlassEffectView(regular)"
        }
        return "NSVisualEffectView(underWindowBackground, behindWindow)"
    }

    var materialIsVisible: Bool {
        !material.isHidden && material.superview != nil && material.frame.width > 1
    }

    /// Whether the system surface is doing the work, so the demo's diagnostic
    /// says what is actually on screen instead of describing our own layers.
    var usesSystemGlass: Bool { usesNativeGlass }

    /// The layers we add above the material, or the system's own.
    var overlayDescription: String {
        if usesNativeGlass {
            return "system highlights, tint in material via tintColor"
        }
        return "top highlight 0.30 → 0 by 40%, bottom shade 0.10"
    }

    // MARK: - Building

    private static func makeMaterial() -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            // `.regular` is the standard glass — frosted enough to read text on
            // over a busy desktop. `.clear` is for content sitting on top of a
            // photo, and is too thin for a legible notes pane.
            glass.style = .regular
            return glass
        }

        let effect = NSVisualEffectView()
        // `underWindowBackground` rather than `hudWindow`: the HUD material is
        // deliberately dark and fairly opaque, which is the slab look being
        // fixed. This one is the same material the system uses under a window.
        effect.material = .underWindowBackground
        // `behindWindow` is what samples the desktop and other apps rather than
        // the window's own contents.
        effect.blendingMode = .behindWindow
        effect.state = .active
        return effect
    }

    private func applyRadius() {
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous

        // The surface is clipped to the silhouette itself, so its blur and its
        // tint corner together even before the notch mask above is applied.
        material.layer?.cornerRadius = radius
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.cornerRadius = radius
        }

        tintView.layer?.cornerRadius = radius
        tintView.layer?.cornerCurve = .continuous
        tintView.layer?.masksToBounds = true
    }
}

/// The appearance inputs the pane needs that are not typography.
///
/// `RenderStyle` owns the type — colours included. This owns the surface: where
/// the text sits, how round the corners are, what the glass is tinted, and how
/// opaque that tint is. Splitting them this way is what keeps the Contrast
/// panel honest: nothing here can force white text.
public struct PaneAppearance {

    public enum Background: Equatable {
        /// Blurred desktop, i.e. the glass.
        case material
        /// Flat translucent tint. No material, so nothing behind is blurred.
        case tint
    }

    public var background: Background
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    /// The material's tint. Its alpha is the pane's fill opacity — keep it low
    /// enough that the blur is still the point: 0.24 default, which puts the
    /// pane's effective fill at 0.24 × 1.00 = 0.24 when `opacity` is neutral.
    /// Anything near v1's 0.73 reads as a solid panel.
    public var tint: NSColor
    /// 0…1, multiplied into the tint's alpha at draw time. This is the
    /// replacement for v1's `window.alphaValue`: it starts at 1.0 (no hidden
    /// darkening) and is a user-facing fill control, not a default.
    public var opacity: CGFloat
    /// The hairline edge. One stroke, or none.
    public var hairline: Bool
    /// A slight text shadow, on the material only. The pane turns
    /// `RenderStyle.shadow` on or off to match; the style says what it looks
    /// like.
    public var textShadow: Bool
    /// Shrink the body until it fits the pane, as v1 did.
    public var autoFit: Bool
    /// Points per second for auto-scroll.
    public var autoScrollSpeed: CGFloat

    public init(
        background: Background = .material,
        padding: CGFloat = 20,
        cornerRadius: CGFloat = 22,
        tint: NSColor = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.24),
        opacity: CGFloat = 1.0,
        hairline: Bool = true,
        textShadow: Bool = true,
        autoFit: Bool = true,
        autoScrollSpeed: CGFloat = 24
    ) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.opacity = opacity
        self.hairline = hairline
        self.textShadow = textShadow
        self.autoFit = autoFit
        self.autoScrollSpeed = autoScrollSpeed
    }

    /// The tint with the opacity folded in. The single place opacity is applied:
    /// with the defaults that is `0.24 × 1.00 = 0.24`, i.e. the desktop keeps
    /// three quarters of its own light through the pane.
    public var effectiveTint: NSColor {
        let alpha = min(max(tint.alphaComponent * opacity, 0), 1)
        return tint.withAlphaComponent(alpha)
    }

    /// The edge colour, chosen so it reads on both a dark and a light tint.
    var hairlineColor: NSColor? {
        guard hairline else { return nil }
        return effectiveTint.paneLuminance > 0.35
            ? NSColor.black.withAlphaComponent(0.16)
            : NSColor.white.withAlphaComponent(0.18)
    }

    // MARK: - Measured contrast

    /// The colour the glass resolves to over a mid-grey desktop.
    ///
    /// Mid-grey is the worst case for the text: a white or black desktop pushes
    /// the surface towards one end, and text either matches it or stands off it,
    /// but 0.5 grey leaves the surface sitting where a mid-light text has the
    /// least room. This is measured against the *composited* colour, not the
    /// tint alone — the tint alone is not what anyone sees.
    public var surfaceOverMidGrey: NSColor {
        let tint = effectiveTint.usingColorSpace(.sRGB) ?? effectiveTint
        let a = min(max(tint.alphaComponent, 0), 1)
        let under: CGFloat = 0.5
        return NSColor(
            srgbRed: tint.redComponent * a + under * (1 - a),
            green: tint.greenComponent * a + under * (1 - a),
            blue: tint.blueComponent * a + under * (1 - a),
            alpha: 1
        )
    }

    /// WCAG 2.1 contrast ratio, 1…21, of `text` against the composited surface.
    public func contrastRatio(of text: NSColor) -> CGFloat {
        let a = PaneContrast.relativeLuminance(text)
        let b = PaneContrast.relativeLuminance(surfaceOverMidGrey)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// WCAG relative luminance. Gamma-linear, unlike `paneLuminance` above, because
/// a contrast ratio is defined on linear light.
enum PaneContrast {
    static func relativeLuminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: CGFloat) -> CGFloat {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent)
            + 0.7152 * linear(c.greenComponent)
            + 0.0722 * linear(c.blueComponent)
    }
}
