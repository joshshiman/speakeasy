import AppKit
import CoreGraphics

/// The pane's silhouette: a rounded rectangle, with a bite taken out of the top
/// edge for the camera housing so the notch shows through.
///
/// Ported from v1 (`Pane.swift:207-262`) unchanged, because the fit against the
/// housing is the thing the user called perfect. The only edits are Swift
/// hygiene: the path is built from the bounds it will be drawn in, and the bite
/// is a `CGRect` in the same space the layout reports it in.
struct PaneShape {
    var size: CGSize
    var radius: CGFloat
    /// Notch cut-out in pane-local coordinates, flush with the top edge.
    var bite: CGRect?

    func path() -> CGPath {
        let rect = CGRect(origin: .zero, size: size)
        guard let bite, bite.width > 1, bite.height > 1 else {
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }

        let x0 = rect.minX
        let y0 = rect.minY
        let x1 = rect.maxX
        let y1 = rect.maxY
        let radius = min(radius, min(size.width, size.height) / 2)
        let inner = min(12, bite.height / 2, bite.width / 2)
        let path = CGMutablePath()

        path.move(to: CGPoint(x: x0, y: y0 + radius))
        path.addQuadCurve(to: CGPoint(x: x0 + radius, y: y0),
                          control: CGPoint(x: x0, y: y0))
        path.addLine(to: CGPoint(x: x1 - radius, y: y0))
        path.addQuadCurve(to: CGPoint(x: x1, y: y0 + radius),
                          control: CGPoint(x: x1, y: y0))
        path.addLine(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: bite.maxX, y: y1))
        path.addLine(to: CGPoint(x: bite.maxX, y: bite.minY + inner))
        path.addQuadCurve(to: CGPoint(x: bite.maxX - inner, y: bite.minY),
                          control: CGPoint(x: bite.maxX, y: bite.minY))
        path.addLine(to: CGPoint(x: bite.minX + inner, y: bite.minY))
        path.addQuadCurve(to: CGPoint(x: bite.minX, y: bite.minY + inner),
                          control: CGPoint(x: bite.minX, y: bite.minY))
        path.addLine(to: CGPoint(x: bite.minX, y: y1))
        path.addLine(to: CGPoint(x: x0, y: y1))
        path.addLine(to: CGPoint(x: x0, y: y0 + radius))
        path.closeSubpath()
        return path
    }
}

/// The pane's edge: one hairline, following the silhouette.
///
/// v1 drew three strokes (6pt at 0.08, 3pt at 0.24, 1pt at 0.10) on top of an
/// 18% black scrim, which read as a heavy rim rather than glass. The scrim is
/// gone and this is the single 1px inner highlight that replaced it — or
/// nothing at all, when the appearance says so.
///
/// It lives outside the mask so the stroke isn't clipped in half by the very
/// silhouette it is tracing.
final class PaneEdgeView: NSView {
    var shape = PaneShape(size: .zero, radius: 18, bite: nil) {
        didSet { needsDisplay = true }
    }
    var hairline: NSColor? {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let hairline,
              let ctx = NSGraphicsContext.current?.cgContext,
              bounds.width > 1, bounds.height > 1
        else { return }

        ctx.saveGState()
        ctx.addPath(shape.path())
        ctx.setStrokeColor(hairline.cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// Brightness of a colour as it reaches the screen, used to pick an edge that
/// reads on both a dark and a light tint. v1 asked the same question
/// (`Pane.swift:441-447`) through the Contrast module; it is four lines, so it
/// lives here rather than pulling the theme system into the pane.
extension NSColor {
    var paneLuminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
    }
}
