import CoreGraphics
import Foundation
import SpeakEasyLayout

/// Everything about the pane that is arithmetic: where it is, where the notch
/// bite lands, where the two handles sit, and what a drag should snap to.
///
/// It is a value, built from a frame and a `ScreenMetrics`, and it imports no
/// AppKit at all. That is deliberate: the handle rects are the fiddly part of
/// "resizing the pane is awkward", and they can be checked — on a notched
/// display, at the minimum size, next to the bite — without a window server.
///
/// All frames are in **screen coordinates**, origin bottom-left, the same space
/// `NSWindow.frame` uses. The bite is the one exception: `PaneLayout` reports it
/// in the pane's own coordinates, so `bite` stays pane-local and
/// `biteOnScreen` does the translation.
public struct PaneGeometry: Equatable {

    /// The pane's window frame.
    public var frame: CGRect
    /// The display it is on. Placement never falls back to `NSScreen.main`.
    public var screen: ScreenMetrics
    /// The silhouette's corner radius, from the appearance.
    public var cornerRadius: CGFloat

    public init(frame: CGRect, screen: ScreenMetrics, cornerRadius: CGFloat = 22) {
        self.frame = frame
        self.screen = screen
        self.cornerRadius = cornerRadius
    }

    // MARK: - Numbers

    /// The drag target. 22pt is small enough to hide in the corner and large
    /// enough to hit with a trackpad.
    public static let resizeHandleSize = CGSize(width: 22, height: 22)
    public static let moveHandleSize = CGSize(width: 22, height: 22)
    /// Gap between the move handle's right edge and the resize handle's left.
    public static let handleGap: CGFloat = 4
    /// How far outside the pane's corner the crosshair still shows. This is the
    /// "2pt frame around the corner" from the design: the resize window is the
    /// handle *plus* this margin on each side, so the cursor turns into a
    /// crosshair slightly before the pane's own edge.
    public static let cursorMargin: CGFloat = 2
    /// Release the move drag this close and it snaps.
    public static let snapDistance: CGFloat = 40
    /// How long the handles stay up after the mouse stops moving over them.
    public static let handleHideDelay: TimeInterval = 1.5
    /// Short grace period when the mouse leaves, so skimming past does not make
    /// them flicker.
    public static let handleExitDelay: TimeInterval = 0.4
    /// Handles keep this much clear of the camera housing's bite.
    public static let biteClearance: CGFloat = 2

    // MARK: - Silhouette

    public var contentSize: CGSize { frame.size }
    public var hasNotch: Bool { screen.hasNotch }

    /// The camera-housing cut-out, in pane coordinates. Non-nil only when the
    /// pane really reaches the top of a display that has a housing.
    public var bite: CGRect? {
        PaneLayout.notchBite(for: frame, screen: screen)
    }

    /// The same cut-out in screen coordinates, for hit-testing the handles
    /// against it.
    public var biteOnScreen: CGRect? {
        guard let bite else { return nil }
        return bite.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    // MARK: - Handles

    /// Resize and move handles, in screen coordinates, at the pane's
    /// bottom-trailing corner.
    ///
    /// The strip is lowered when it would otherwise sit inside the notch bite.
    /// On every housing this app ships for, the bite is at the top of the pane
    /// and the handles are at the bottom, so nothing moves; the adjustment is
    /// there so that a very short custom pane cannot put a handle under the
    /// housing, where it would be both invisible and unclickable.
    public var handleRects: (resize: CGRect, move: CGRect) {
        let h = max(Self.resizeHandleSize.height, Self.moveHandleSize.height)
        var y = frame.minY

        if let bite = biteOnScreen, y + h + Self.cursorMargin > bite.minY {
            y = max(frame.minY, bite.minY - h - Self.biteClearance)
        }

        let resize = CGRect(
            x: frame.maxX - Self.resizeHandleSize.width,
            y: y,
            width: Self.resizeHandleSize.width,
            height: Self.resizeHandleSize.height
        )
        let move = CGRect(
            x: resize.minX - Self.handleGap - Self.moveHandleSize.width,
            y: y,
            width: Self.moveHandleSize.width,
            height: Self.moveHandleSize.height
        )
        return (resize, move)
    }

    /// The resize handle's square: flush with the pane's bottom-right corner.
    public var resizeHandleRect: CGRect { handleRects.resize }

    /// The size of the resize handle's *window*: the handle plus the 2pt cursor
    /// frame. Available without a pane frame, so the controller can create the
    /// window before it knows where it goes.
    public static var resizeWindowSize: CGSize {
        CGSize(
            width: resizeHandleSize.width + cursorMargin * 2,
            height: resizeHandleSize.height + cursorMargin * 2
        )
    }

    /// The resize window's frame: the handle plus 2pt on every side, so the
    /// crosshair starts just outside the pane's corner.
    public var resizeHitRect: CGRect {
        resizeHandleRect.insetBy(dx: -Self.cursorMargin, dy: -Self.cursorMargin)
    }

    /// The move handle, immediately left of the resize handle.
    public var moveHandleRect: CGRect { handleRects.move }

    /// Everything the two handles cover. Used to keep them out of the bite.
    public var handleRegion: CGRect {
        resizeHitRect.union(moveHandleRect)
    }

    /// True when a rect would be swallowed by the camera housing.
    public func intersectsBite(_ rect: CGRect) -> Bool {
        guard let bite = biteOnScreen else { return false }
        return rect.intersects(bite)
    }

    // MARK: - Snapping

    /// The pane's frame for a snap position on this display.
    public func snapFrame(_ position: SnapPosition) -> CGRect {
        PaneLayout.frame(for: position, screen: screen, savedCustom: nil)
    }

    /// Where a move drag lands if it is released with the window at `proposed`,
    /// together with the outlines the drag was showing.
    ///
    /// The ghost and the release are one computation on purpose. An outline is a
    /// promise about where the pane will land, and a promise kept by a second
    /// copy of the same arithmetic is not kept — the two drift apart the first
    /// time someone touches one of them. `PaneChecks` asserts they still agree,
    /// across every snapped release in a sweep of the screen.
    public struct DropPlan: Equatable {
        /// The frame the window ends up at.
        public var frame: CGRect
        /// The snap it landed on. `.custom` means free placement, and `frame` is
        /// then just `proposed` clamped to the display.
        public var position: SnapPosition
        /// The outline drawn for each target, in screen coordinates. Both are
        /// always present: the drag shows both, the active one emphasised.
        public var underCameraGhost: CGRect
        public var bottomGhost: CGRect

        public func ghostFrame(for position: SnapPosition) -> CGRect {
            position == .bottom ? bottomGhost : underCameraGhost
        }

        /// Whether this release is the snap the outline was advertising.
        public var keepsItsPromise: Bool {
            position == .custom || ghostFrame(for: position) == frame
        }
    }

    /// Resolve a proposed frame into the frame a release would deliver.
    ///
    /// Distance is measured between origins (`snapTarget`), so a release within
    /// `snapDistance` of a target lands on that target's *exact* frame — not on
    /// the nearest point to where the pointer let go, and not on the pointer's
    /// frame nudged towards it. That exactness is the feel: the notch position is
    /// re-derived from the display on every release, so it cannot drift by a
    /// point over a hundred drags or depend on which way you came in.
    public func dropPlan(proposed: CGRect) -> DropPlan {
        let clamped = PaneLayout.clamped(proposed, to: screen)
        let underCamera = snapFrame(.underCamera)
        let bottom = snapFrame(.bottom)

        guard let target = snapTarget(near: clamped) else {
            return DropPlan(
                frame: clamped,
                position: .custom,
                underCameraGhost: underCamera,
                bottomGhost: bottom
            )
        }

        // Re-read the target's frame rather than reusing the pointer's position:
        // `snapFrame` is the same function `applyFrame` uses on a `place(…)`.
        return DropPlan(
            frame: target == .bottom ? bottom : underCamera,
            position: target,
            underCameraGhost: underCamera,
            bottomGhost: bottom
        )
    }

    /// Which snap the dragged frame is close enough to, if any. Distance is
    /// measured between the two origins, and the nearer of the two wins, so a
    /// pane dragged up from the bottom towards the camera doesn't snap to the
    /// bottom just because it started there.
    public func snapTarget(near proposed: CGRect) -> SnapPosition? {
        var best: (position: SnapPosition, distance: CGFloat)?
        for position in [SnapPosition.underCamera, .bottom] {
            let target = snapFrame(position)
            let dx = target.minX - proposed.minX
            let dy = target.minY - proposed.minY
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance <= Self.snapDistance else { continue }
            if best == nil || distance < best!.distance {
                best = (position, distance)
            }
        }
        return best?.position
    }

    // MARK: - Content

    /// Title, dots and body for the current size and bite. `PaneLayout` owns the
    /// arithmetic; this only supplies the pane's numbers.
    public func arrangement(
        padding: CGFloat,
        titleHeight: CGFloat,
        dotsWidth: CGFloat
    ) -> PaneLayout.Arrangement {
        PaneLayout.arrangement(
            contentSize: contentSize,
            screen: screen,
            bite: bite,
            padding: padding,
            titleHeight: titleHeight,
            dotsWidth: dotsWidth
        )
    }
}
