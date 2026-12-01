import CoreGraphics
import Foundation

/// Everything the pane needs to know about a display, and nothing else.
///
/// The point of this type is that it is plain data: a test can construct the
/// geometry of a 14" M4 MacBook Pro, a display with no housing, or a 6K monitor
/// without any of them being plugged in. All placement math is computed from
/// these values, which is what makes the notch fit portable to any machine.
public struct ScreenMetrics: Equatable, Sendable {
    /// The full frame, in the global display coordinate space.
    public var frame: CGRect
    /// The visible frame (frame minus menu bar and Dock).
    public var visibleFrame: CGRect
    /// `NSScreen.safeAreaInsets.top`. Zero on a display with no camera housing.
    public var safeAreaTop: CGFloat
    /// `NSScreen.auxiliaryTopLeftArea` — the strip left of the housing.
    public var auxiliaryTopLeft: CGRect?
    /// `NSScreen.auxiliaryTopRightArea` — the strip right of the housing.
    public var auxiliaryTopRight: CGRect?

    public init(
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat = 0,
        auxiliaryTopLeft: CGRect? = nil,
        auxiliaryTopRight: CGRect? = nil
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
    }

    /// A display with a camera housing: safe-area inset present and both flank
    /// rectangles reported, with a real gap between them.
    ///
    /// Ported from v1 `Pane.swift:570-579`. The gap check is what rules out the
    /// degenerate case where the auxiliary areas abut.
    public var notchRect: CGRect? {
        guard safeAreaTop > 0,
              let left = auxiliaryTopLeft,
              let right = auxiliaryTopRight,
              right.minX > left.maxX
        else { return nil }
        return CGRect(
            x: left.maxX,
            y: frame.maxY - safeAreaTop,
            width: right.minX - left.maxX,
            height: safeAreaTop
        )
    }

    public var hasNotch: Bool { notchRect != nil }
}

/// Where the pane sits. Ordering matches the persisted raw values in v1, so a
/// saved preference still means the same thing.
public enum SnapPosition: Int, Codable, CaseIterable, Sendable {
    case underCamera = 0
    case bottom = 1
    case custom = 2

    public var label: String {
        switch self {
        case .underCamera: return "Under camera"
        case .bottom: return "Bottom"
        case .custom: return "Custom"
        }
    }
}
