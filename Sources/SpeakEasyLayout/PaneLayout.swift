import CoreGraphics
import Foundation

/// Where the pane goes and how its parts divide the space.
///
/// This is the placement half of v1's `PaneController` lifted out of AppKit and
/// stripped to arithmetic: every function takes a `ScreenMetrics` instead of an
/// `NSScreen`, so the geometry of a notched 14" MacBook, a 4K external display
/// or an ultrawide can be checked without any of them being plugged in.
///
/// Line references are to v1 at `caf6a2f` (`speakeasy-v1/Sources/Pane.swift`).
/// Numbers are ported verbatim, including the odd ones. `Fixtures/geometry.json`
/// holds v1's own output on the machine it was captured on, and
/// `Sources/SpeakEasyChecks/LayoutChecks.swift` asserts this file still matches
/// it to within half a point. If you change a constant here, the pane moves.
public enum PaneLayout {

    // MARK: - Numbers, all from v1

    /// Smallest pane the resize grip allows (`PaneGrip.minSize`, v1:176).
    static let minSize = CGSize(width: 240, height: 80)

    // Bottom snap (v1:605-609).
    static let bottomWidthCap: CGFloat = 920
    static let bottomWidthFraction: CGFloat = 0.66
    static let bottomHeight: CGFloat = 170
    static let bottomMargin: CGFloat = 40

    // Under-camera snap (v1:614-632).
    static let bodyHeight: CGFloat = 150
    static let cameraExtraWidth: CGFloat = 440
    static let cameraMinWidth: CGFloat = 560
    static let cameraWidthFraction: CGFloat = 0.62
    static let noHousingWidthFraction: CGFloat = 0.42
    static let noHousingMinWidth: CGFloat = 560
    static let noHousingMaxWidth: CGFloat = 820
    static let noHousingTopGap: CGFloat = 8

    // Notch bite (v1:653-662).
    static let topEdgeTolerance: CGFloat = 2
    static let biteClearance: CGFloat = 4

    // Content arrangement (v1:923-1046).
    static let minInnerWidth: CGFloat = 40
    static let minTitleWidth: CGFloat = 10
    static let minBodyHeight: CGFloat = 10
    static let dotsHeight: CGFloat = 12
    /// Extra room a stacked header row gets over the title's own height.
    static let titleRowExtra: CGFloat = 5
    /// Gap between the header row (or the notch row) and the body.
    static let headerBodyGap: CGFloat = 4
    /// The body never sits further than this off the bottom edge, whatever the
    /// theme's padding says. Keeps a big padding from eating the last line.
    static let bodyBottomCap: CGFloat = 8
    static let titleDotsGap: CGFloat = 12
    static let flankTitleGap: CGFloat = 10
    static let flankDotsGap: CGFloat = 10
    /// A flank strip narrower than this cannot hold its label, so it collapses.
    static let flankMinTitleStrip: CGFloat = 90
    static let flankMinDotsStrip: CGFloat = 60

    // MARK: - Frames

    /// The pane for a snap position. `.custom` falls back to the bottom frame
    /// when nothing was ever dragged, which is what v1's `savedFrame` did
    /// (v1:634-641) before `loadFrame` clamped it (v1:643-649).
    public static func frame(
        for position: SnapPosition,
        screen: ScreenMetrics,
        savedCustom: CGRect?
    ) -> CGRect {
        switch position {
        case .underCamera:
            return clamped(underCameraFrame(screen: screen), to: screen)
        case .bottom:
            return clamped(bottomFrame(screen: screen), to: screen)
        case .custom:
            return clamped(savedCustom ?? bottomFrame(screen: screen), to: screen)
        }
    }

    /// Low and wide, across the bottom of the display (v1:605-609).
    public static func bottomFrame(screen: ScreenMetrics) -> CGRect {
        let f = screen.frame
        let width = min(bottomWidthCap, f.width * bottomWidthFraction)
        return CGRect(
            x: f.midX - width / 2,
            y: f.minY + bottomMargin,
            width: width,
            height: bottomHeight
        )
    }

    /// Tucked against the top of the screen, centred on the camera housing and
    /// tall enough to reach past it (v1:614-632).
    ///
    /// On a display with no housing this becomes "just under the menu bar",
    /// which is the same idea near the same eye-line.
    public static func underCameraFrame(screen: ScreenMetrics) -> CGRect {
        let f = screen.frame

        if let notch = screen.notchRect {
            let width = min(
                max(notch.width + cameraExtraWidth, cameraMinWidth),
                f.width * cameraWidthFraction
            )
            let height = bodyHeight + notch.height
            return CGRect(
                x: notch.midX - width / 2,
                y: f.maxY - height,
                width: width,
                height: height
            )
        }

        let visible = screen.visibleFrame
        let width = min(max(f.width * noHousingWidthFraction, noHousingMinWidth), noHousingMaxWidth)
        return CGRect(
            x: f.midX - width / 2,
            y: visible.maxY - bodyHeight - noHousingTopGap,
            width: width,
            height: bodyHeight
        )
    }

    /// Keep a frame usable: big enough to hold text, no bigger than the display,
    /// and fully on it (v1:664-672).
    ///
    /// Off-screen origins are pulled back to the nearest edge rather than
    /// rejected, so a saved frame from a display that is no longer attached
    /// still lands somewhere the presenter can see and grab it.
    public static func clamped(_ frame: CGRect, to screen: ScreenMetrics) -> CGRect {
        let s = screen.frame
        var r = frame
        r.size.width = min(max(r.width, minSize.width), s.width)
        r.size.height = min(max(r.height, minSize.height), s.height)
        r.origin.x = min(max(r.minX, s.minX), s.maxX - r.width)
        r.origin.y = min(max(r.minY, s.minY), s.maxY - r.height)
        return r
    }

    /// The cut-out for the camera housing, in the pane's own coordinates —
    /// origin bottom-left, flipped for drawing, top edge at `frame.height`.
    ///
    /// `nil` unless the pane really reaches the top of a screen that has a
    /// housing: within 2pt of the top edge, and the housing horizontally inside
    /// the pane with 4pt of card to spare on both sides. Without that margin the
    /// bite would eat a corner and the silhouette would look broken.
    ///
    /// Ported from v1's `localNotch(for:)` (v1:653-662), including the fact that
    /// the 4pt is only ever taken off the right-hand side of the cut-out.
    public static func notchBite(for frame: CGRect, screen: ScreenMetrics) -> CGRect? {
        guard let notch = screen.notchRect else { return nil }
        guard abs(frame.maxY - screen.frame.maxY) < topEdgeTolerance else { return nil }

        let x = notch.minX - frame.minX
        guard x > biteClearance, x + notch.width < frame.width - biteClearance else { return nil }

        return CGRect(
            x: x,
            y: frame.height - notch.height,
            width: max(1, notch.width - biteClearance),
            height: notch.height
        )
    }

    // MARK: - Content arrangement

    /// Title, page dots and body, placed inside the pane.
    ///
    /// Two shapes, and which one you get is decided by the housing:
    ///
    /// * **flank** — the strips either side of the notch are wide enough to hold
    ///   the title (left) and the dots (right). Both sit on the notch row, so the
    ///   header costs no vertical space and the body starts right below the
    ///   housing.
    /// * **stacked** — everything gets a normal header row under the notch (or
    ///   under the top edge when there is no notch), and the body starts below it.
    ///
    /// All rects are in the pane's coordinate space, origin bottom-left.
    ///
    /// - Parameters:
    ///   - contentSize: the pane's size, i.e. its window's content bounds.
    ///   - screen: used only to know whether the display has a housing at all.
    ///   - bite: `notchBite(for:screen:)` for the current frame; `nil` when the
    ///     pane is not touching the top edge.
    ///   - padding: the theme's padding, used on all four sides of the body.
    ///   - titleHeight: the *text* height of the title, i.e.
    ///     `ceil(font.ascender - font.descender)`. Zero means the card has no
    ///     title: the header row collapses to just the dots and the body starts
    ///     at the top inset. The 5pt of breathing room a stacked header gets is
    ///     added here, not by the caller.
    ///
    ///     The one place this is not v1 verbatim: in flank mode a zero
    ///     `titleHeight` produces a zero-height title rect, where v1 measured a
    ///     frame for the label it then hid. Nothing draws either way.
    ///   - dotsWidth: the page indicator's intrinsic width.
    public static func arrangement(
        contentSize: CGSize,
        screen: ScreenMetrics,
        bite: CGRect?,
        padding: CGFloat,
        titleHeight: CGFloat,
        dotsWidth: CGFloat
    ) -> Arrangement {
        let width = contentSize.width
        let height = contentSize.height
        let innerWidth = max(minInnerWidth, width - padding * 2)
        let bodyBottom = min(padding, bodyBottomCap)

        // v1:931-933. Both strips have to be usable, not just the left one, and
        // there is no flanking on a display that has no housing to flank.
        let flankingNotch = screen.hasNotch ? bite : nil

        if let notch = flankingNotch,
           notch.minX - padding > flankMinTitleStrip,
           width - padding - notch.maxX > flankMinDotsStrip {
            // v1:986-1010.
            let notchInset = notch.height
            let row = height - notchInset

            let titleRect = CGRect(
                x: padding,
                y: row + (notchInset - titleHeight) / 2,
                width: max(minTitleWidth, notch.minX - padding - flankTitleGap),
                height: titleHeight
            )

            let rightEdge = width - padding
            let rightStart = notch.maxX + flankDotsGap
            let dotsRect = CGRect(
                x: max(rightStart, rightEdge - dotsWidth),
                y: row + (notchInset - dotsHeight) / 2,
                width: min(dotsWidth, rightEdge - rightStart),
                height: dotsHeight
            )

            let bodyTop = row - headerBodyGap
            return Arrangement(
                mode: .flank,
                titleRect: titleRect,
                dotsRect: dotsRect,
                bodyRect: CGRect(
                    x: padding,
                    y: bodyBottom,
                    width: innerWidth,
                    height: max(minBodyHeight, bodyTop - bodyBottom)
                )
            )
        }

        // v1:1011-1031.
        let notchInset = flankingNotch?.height ?? 0
        let topY = height - padding - notchInset
        let titled = titleHeight > 0
        let headerRow = max(titled ? titleHeight + titleRowExtra : 0, dotsHeight)
        let headerY = topY - headerRow

        let titleRect = CGRect(
            x: padding,
            y: headerY,
            width: max(minTitleWidth, innerWidth - dotsWidth - titleDotsGap),
            height: headerRow
        )
        let dotsRect = CGRect(
            x: width - padding - dotsWidth,
            y: headerY + (headerRow - dotsHeight) / 2,
            width: dotsWidth,
            height: dotsHeight
        )

        // An untitled card skips the row entirely, body included. That means the
        // body region starts level with the dots rather than below them, exactly
        // as v1 does it; no title, no line to read past.
        let bodyTop = titled ? headerY - headerBodyGap : topY
        return Arrangement(
            mode: .stacked,
            titleRect: titleRect,
            dotsRect: dotsRect,
            bodyRect: CGRect(
                x: padding,
                y: bodyBottom,
                width: innerWidth,
                height: max(minBodyHeight, bodyTop - bodyBottom)
            )
        )
    }

    /// The three regions of the pane's content, in pane coordinates.
    public struct Arrangement: Equatable, Sendable {
        public enum Mode: Equatable, Sendable {
            /// Title and dots beside the housing, body directly below it.
            case flank
            /// A header row under the housing (or the top edge), body below it.
            case stacked
        }

        public var mode: Mode
        public var titleRect: CGRect
        public var dotsRect: CGRect
        public var bodyRect: CGRect

        public init(mode: Mode, titleRect: CGRect, dotsRect: CGRect, bodyRect: CGRect) {
            self.mode = mode
            self.titleRect = titleRect
            self.dotsRect = dotsRect
            self.bodyRect = bodyRect
        }
    }
}
