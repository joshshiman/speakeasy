import Foundation
import SpeakEasyLayout

/// Placement math against v1's own output.
///
/// `Fixtures/geometry.json` was captured by compiling v1 and calling its frame
/// functions (see `_provenance` in the file). Those cases are the ones that must
/// not move by a point. The rest construct displays that are not plugged in —
/// 4K, ultrawide, a synthetic 14" M4, a pane dragged half off-screen — and check
/// the placement rules hold there too.
enum LayoutChecks {
    static func run() {
        guard let fixture = loadFixture() else { return }
        golden(fixture)
        noHousing()
        synthetic14Inch()
        clamping(fixture)
        notchBite(fixture)
        arrangement(fixture)
    }

    // MARK: - The golden fixture

    /// Everything v1 computed on this machine, to within half a point. Any drift
    /// here means the rewrite moves the pane.
    private static func golden(_ fixture: Fixture) {
        checks.suite("layout — golden fixture") {
            let screen = fixture.screen.metrics

            checks.check("fixture screen has a camera housing", screen.hasNotch)
            if let notch = screen.notchRect {
                checks.rect("notch rect", notch, fixture.notch.cgRect, tolerance: 0.5)
            }

            let underCamera = PaneLayout.frame(for: .underCamera, screen: screen, savedCustom: nil)
            let bottom = PaneLayout.frame(for: .bottom, screen: screen, savedCustom: nil)

            checks.rect("under-camera frame (raw)", PaneLayout.underCameraFrame(screen: screen),
                        fixture.frames.underCamera.cgRect, tolerance: 0.5)
            checks.rect("under-camera frame (clamped)", underCamera,
                        fixture.frames.underCameraClamped.cgRect, tolerance: 0.5)
            checks.rect("bottom frame (raw)", PaneLayout.bottomFrame(screen: screen),
                        fixture.frames.bottom.cgRect, tolerance: 0.5)
            checks.rect("bottom frame (clamped)", bottom,
                        fixture.frames.bottomClamped.cgRect, tolerance: 0.5)

            // Snap positions are already on-screen on this display, so clamping
            // must be a no-op. If it were not, the pane would drift every time
            // the position was re-applied.
            checks.rect("clamping under-camera changes nothing", underCamera,
                        PaneLayout.underCameraFrame(screen: screen), tolerance: 0.5)
            checks.rect("clamping bottom changes nothing", bottom,
                        PaneLayout.bottomFrame(screen: screen), tolerance: 0.5)

            checks.rect("no saved custom frame falls back to bottom",
                        PaneLayout.frame(for: .custom, screen: screen, savedCustom: nil),
                        fixture.frames.bottom.cgRect, tolerance: 0.5)

            // The pane is 4pt wider than the notch on each side of the bite, and
            // reaches exactly to the top edge of the screen.
            checks.close("under-camera pane reaches the top edge",
                         Double(underCamera.maxY), Double(screen.frame.maxY), tolerance: 0.5)
            checks.close("under-camera pane spans the housing",
                         Double(underCamera.height),
                         Double(150 + screen.safeAreaTop), tolerance: 0.5)

            if let expectedBite = fixture.bites.underCamera?.cgRect {
                if let bite = PaneLayout.notchBite(for: underCamera, screen: screen) {
                    checks.rect("notch bite of the under-camera pane", bite, expectedBite, tolerance: 0.5)
                    checks.close("bite width is the housing less 4pt",
                                 Double(bite.width), Double(fixture.notch.width - 4), tolerance: 0.5)
                } else {
                    checks.check("notch bite of the under-camera pane — expected a bite, got nil", false)
                }
            }
            checks.check("the bottom pane is too low to bite",
                        PaneLayout.notchBite(for: bottom, screen: screen) == nil)

            // Arrangement, replayed from the inputs v1 used.
            for c in fixture.arrangements {
                let bite = c.bite?.cgRect
                let got = PaneLayout.arrangement(
                    contentSize: c.contentSize.cgSize,
                    screen: screen,
                    bite: bite,
                    padding: c.padding,
                    titleHeight: c.titleHeight,
                    dotsWidth: c.dotsWidth
                )
                checks.check("\(c.name): \(c.mode) mode",
                             String(describing: got.mode) == c.mode)
                checks.rect("\(c.name): title", got.titleRect, c.titleRect.cgRect, tolerance: 0.5)
                checks.rect("\(c.name): dots", got.dotsRect, c.dotsRect.cgRect, tolerance: 0.5)
                checks.rect("\(c.name): body", got.bodyRect, c.bodyRect.cgRect, tolerance: 0.5)
            }
        }
    }

    // MARK: - Displays with no housing

    private static func noHousing() {
        checks.suite("layout — display with no housing") {
            // External 4K, 3840 x 2160, 25pt of menu bar.
            let fourK = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                visibleFrame: CGRect(x: 0, y: 0, width: 3840, height: 2135)
            )
            checks.check("4K reports no housing", !fourK.hasNotch)
            checks.check("4K has no notch rect", fourK.notchRect == nil)

            // width = min(max(3840 * 0.42 = 1612.8, 560), 820) = 820
            // x = 1920 - 410; y = 2135 - 150 - 8 = 1977
            let camera4K = PaneLayout.frame(for: .underCamera, screen: fourK, savedCustom: nil)
            checks.rect("4K under-camera tucks under the menu bar",
                        camera4K, CGRect(x: 1510, y: 1977, width: 820, height: 150), tolerance: 0.5)
            checks.close("4K under-camera sits 8pt below the visible frame's top",
                         Double(camera4K.maxY), Double(fourK.visibleFrame.maxY - 8), tolerance: 0.5)
            checks.check("4K under-camera is smaller than its 0.42 fraction would be",
                         camera4K.width == 820)
            checks.check("4K under-camera never bites", PaneLayout.notchBite(for: camera4K, screen: fourK) == nil)

            // width = min(920, 3840 * 0.66 = 2534.4) = 920, so it is the cap.
            checks.rect("4K bottom is capped at 920pt wide",
                        PaneLayout.frame(for: .bottom, screen: fourK, savedCustom: nil),
                        CGRect(x: 1460, y: 40, width: 920, height: 170), tolerance: 0.5)

            // Ultrawide 5120 x 1440, 25pt of menu bar.
            let ultrawide = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 5120, height: 1440),
                visibleFrame: CGRect(x: 0, y: 0, width: 5120, height: 1415)
            )
            checks.check("ultrawide reports no housing", !ultrawide.hasNotch)
            checks.rect("ultrawide under-camera stays 820pt wide",
                        PaneLayout.frame(for: .underCamera, screen: ultrawide, savedCustom: nil),
                        CGRect(x: 2150, y: 1257, width: 820, height: 150), tolerance: 0.5)
            checks.rect("ultrawide bottom stays 920pt wide",
                        PaneLayout.frame(for: .bottom, screen: ultrawide, savedCustom: nil),
                        CGRect(x: 2100, y: 40, width: 920, height: 170), tolerance: 0.5)

            // A small display is where the fractions, not the caps, decide.
            // bottom width = min(920, 1280 * 0.66 = 844.8) = 844.8
            // under-camera width = min(max(537.6, 560), 820) = 560, the minimum.
            let small = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
                visibleFrame: CGRect(x: 0, y: 0, width: 1280, height: 775)
            )
            checks.rect("1280-wide display: bottom is 66% wide, not 920",
                        PaneLayout.frame(for: .bottom, screen: small, savedCustom: nil),
                        CGRect(x: 217.6, y: 40, width: 844.8, height: 170), tolerance: 0.5)
            checks.rect("1280-wide display: under-camera hits the 560pt floor",
                        PaneLayout.frame(for: .underCamera, screen: small, savedCustom: nil),
                        CGRect(x: 360, y: 617, width: 560, height: 150), tolerance: 0.5)

            // A handed-in bite is not enough to make a housing appear.
            let fakeBite = CGRect(x: 200, y: 120, width: 175, height: 32)
            let arrangement = PaneLayout.arrangement(
                contentSize: CGSize(width: 820, height: 150), screen: fourK, bite: fakeBite,
                padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("a bite on a display with no housing still stacks",
                         arrangement.mode == .stacked)
            checks.close("stacked ignores a bite passed without a housing",
                         Double(arrangement.titleRect.maxY), 150 - 20, tolerance: 0.5)
        }
    }

    // MARK: - A notched Mac that is not this one

    /// Synthetic 14" M4 MacBook Pro: 1512 x 982 pt, 32pt of safe area, a 185pt
    /// housing centred on the display. Values chosen from the shape of a real
    /// one — the point is that the maths is driven by the three numbers
    /// `ScreenMetrics` carries, not by this Mac's 179pt housing.
    private static func synthetic14Inch() {
        checks.suite("layout — synthetic 14-inch notched display") {
            let screen = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
            )

            checks.check("14-inch has a housing", screen.hasNotch)
            checks.rect("14-inch notch rect", screen.notchRect ?? .zero,
                        CGRect(x: 663.5, y: 950, width: 185, height: 32), tolerance: 0.5)

            // width = min(max(185 + 440 = 625, 560), 1512 * 0.62 = 937.44) = 625
            // x = notch.midX 756 - 312.5 = 443.5; y = 982 - (150 + 32) = 800
            let pane = PaneLayout.frame(for: .underCamera, screen: screen, savedCustom: nil)
            checks.rect("14-inch under-camera", pane,
                        CGRect(x: 443.5, y: 800, width: 625, height: 182), tolerance: 0.5)
            checks.close("14-inch pane is centred on the housing",
                         Double(pane.midX), Double(screen.notchRect?.midX ?? 0), tolerance: 0.5)

            let bite = PaneLayout.notchBite(for: pane, screen: screen)
            checks.rect("14-inch bite", bite ?? .zero,
                        CGRect(x: 220, y: 150, width: 181, height: 32), tolerance: 0.5)

            // Left strip 220 - 20 = 200 > 90, right 625 - 20 - 401 = 204 > 60.
            let a = PaneLayout.arrangement(
                contentSize: pane.size, screen: screen, bite: bite,
                padding: 20, titleHeight: 22, dotsWidth: 25
            )
            checks.check("14-inch under-camera flanks the housing", a.mode == .flank)
            checks.rect("14-inch flank title", a.titleRect,
                        CGRect(x: 20, y: 155, width: 190, height: 22), tolerance: 0.5)
            checks.rect("14-inch flank dots", a.dotsRect,
                        CGRect(x: 580, y: 160, width: 25, height: 12), tolerance: 0.5)
            checks.rect("14-inch flank body", a.bodyRect,
                        CGRect(x: 20, y: 8, width: 585, height: 138), tolerance: 0.5)

            // A display whose auxiliary areas abut is not a notched display.
            let degenerate = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 756, height: 32),
                auxiliaryTopRight: CGRect(x: 756, y: 950, width: 756, height: 32)
            )
            checks.check("abutting auxiliary areas are not a housing", !degenerate.hasNotch)
            checks.check("no housing, no bite",
                         PaneLayout.notchBite(for: PaneLayout.underCameraFrame(screen: degenerate),
                                              screen: degenerate) == nil)
        }
    }

    // MARK: - Clamping

    private static func clamping(_ fixture: Fixture) {
        checks.suite("layout — clamped") {
            let screen = fixture.screen.metrics
            let s = screen.frame

            let minimum = PaneLayout.clamped(CGRect(x: -800, y: -400, width: 120, height: 60), to: screen)
            checks.rect("a saved frame off the bottom-left is pulled on-screen at minimum size",
                        minimum, CGRect(x: 0, y: 0, width: 240, height: 80), tolerance: 0.5)
            checks.close("minimum width is 240", Double(minimum.width), 240, tolerance: 0.5)
            checks.close("minimum height is 80", Double(minimum.height), 80, tolerance: 0.5)

            let oversize = PaneLayout.clamped(CGRect(x: 0, y: 0, width: 4000, height: 3000), to: screen)
            checks.rect("a frame larger than the display becomes the display",
                        oversize, s, tolerance: 0.5)

            let pastTopRight = PaneLayout.clamped(CGRect(x: 1400, y: 900, width: 640, height: 400), to: screen)
            checks.rect("a frame past the top-right corner is pinned to the screen edge",
                        pastTopRight,
                        CGRect(x: s.maxX - 640, y: s.maxY - 400, width: 640, height: 400),
                        tolerance: 0.5)
            checks.close("pinned frame still ends exactly at the right edge",
                         Double(pastTopRight.maxX), Double(s.maxX), tolerance: 0.5)

            // Remembered on a display that is no longer attached.
            let stranger = CGRect(x: 2500, y: 1200, width: 920, height: 170)
            let landed = PaneLayout.frame(for: .custom, screen: screen, savedCustom: stranger)
            checks.rect("a frame from a bigger display lands on this one",
                        landed,
                        CGRect(x: s.maxX - 920, y: s.maxY - 170, width: 920, height: 170),
                        tolerance: 0.5)
            checks.check("…and is fully visible",
                        s.contains(landed) && landed.width == 920 && landed.height == 170)

            // A frame that already fits is returned untouched. Nudging must not
            // resize the pane a presenter chose.
            let fits = CGRect(x: 400, y: 300, width: 519, height: 200)
            checks.rect("a frame that fits is left alone",
                        PaneLayout.frame(for: .custom, screen: screen, savedCustom: fits),
                        fits, tolerance: 0.5)

            let tiny = PaneLayout.clamped(CGRect(x: 100, y: 100, width: 1, height: 1), to: screen)
            checks.check("a 1x1 saved frame is grown to 240x80 at the same origin",
                        tiny.origin == CGPoint(x: 100, y: 100)
                            && tiny.width == 240 && tiny.height == 80)

            // A second display sits at a non-zero origin, so every "is it
            // on-screen" test has to use the screen's own bounds, not zero.
            let second = ScreenMetrics(
                frame: CGRect(x: 1470, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 1470, y: 0, width: 1920, height: 1055)
            )
            checks.rect("second display: bottom frame is centred on it, not on the origin",
                        PaneLayout.frame(for: .bottom, screen: second, savedCustom: nil),
                        CGRect(x: 1970, y: 40, width: 920, height: 170), tolerance: 0.5)
            checks.rect("second display: an off-screen frame lands in its bottom-left",
                        PaneLayout.frame(
                            for: .custom, screen: second,
                            savedCustom: CGRect(x: -500, y: -300, width: 300, height: 200)
                        ),
                        CGRect(x: 1470, y: 0, width: 300, height: 200), tolerance: 0.5)
        }
    }

    // MARK: - The notch bite

    private static func notchBite(_ fixture: Fixture) {
        checks.suite("layout — notch bite") {
            let screen = fixture.screen.metrics
            let topEdge = screen.frame.maxY
            let biteInFrame = fixture.frames.underCamera.cgRect
            let notch = fixture.notch.cgRect

            // The pane is 619 wide and the bite 175, so there is 444pt of slack:
            // generous for the ±edges below.
            func frame(minX: CGFloat, bottom: CGFloat) -> CGRect {
                CGRect(x: minX, y: bottom, width: biteInFrame.width, height: biteInFrame.height)
            }

            checks.check("a pane flush with the top edge bites",
                        PaneLayout.notchBite(for: frame(minX: 426, bottom: topEdge - 182), screen: screen) != nil)

            checks.check("1.9pt below the top edge still bites",
                        PaneLayout.notchBite(for: frame(minX: 426, bottom: topEdge - 182 - 1.9), screen: screen) != nil)
            checks.check("2.1pt below the top edge does not bite",
                        PaneLayout.notchBite(for: frame(minX: 426, bottom: topEdge - 182 - 2.1), screen: screen) == nil)
            checks.check("a pane floating mid-screen does not bite",
                        PaneLayout.notchBite(for: fixture.frames.bottom.cgRect, screen: screen) == nil)

            // Housing 646…825. x = notch.minX - frame.minX.
            checks.check("4pt of clearance on the left is not enough",
                        PaneLayout.notchBite(for: frame(minX: notch.minX - 4, bottom: topEdge - 182), screen: screen) == nil)
            checks.check("5pt of clearance on the left bites",
                        PaneLayout.notchBite(for: frame(minX: notch.minX - 5, bottom: topEdge - 182), screen: screen) != nil)
            checks.check("the housing exactly on the right edge does not bite",
                        PaneLayout.notchBite(for: frame(minX: notch.maxX - 619 + 4, bottom: topEdge - 182), screen: screen) == nil)
            checks.check("…with 5pt to spare it does",
                        PaneLayout.notchBite(for: frame(minX: notch.maxX - 619 + 5, bottom: topEdge - 182), screen: screen) != nil)

            // The bite moves with the pane and always hangs off the top edge.
            if let shifted = PaneLayout.notchBite(for: frame(minX: 416, bottom: topEdge - 182), screen: screen) {
                checks.close("bite x follows the pane", Double(shifted.minX),
                             Double(notch.minX - 416), tolerance: 0.5)
                checks.close("bite reaches the pane's top edge", Double(shifted.maxY), 182, tolerance: 0.5)
                checks.close("bite height is the housing height", Double(shifted.height), 32, tolerance: 0.5)
                checks.close("bite width is the housing less 4pt", Double(shifted.width), 175, tolerance: 0.5)
            } else {
                checks.check("shifted pane should still bite", false)
            }

            // A very short pane: v1 clamps the bite to at least 1pt wide rather
            // than letting it vanish or go negative.
            let sliver = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 756, height: 32),
                auxiliaryTopRight: CGRect(x: 757, y: 950, width: 755, height: 32)
            )
            if let thin = PaneLayout.notchBite(
                for: CGRect(x: 0, y: 982 - 90, width: 1512, height: 90), screen: sliver
            ) {
                checks.check("a 1pt housing still yields a bite", thin.width >= 1)
            } else {
                checks.check("a 1pt housing should still yield a bite", false)
            }
        }
    }

    // MARK: - Arrangement on its own

    private static func arrangement(_ fixture: Fixture) {
        checks.suite("layout — arrangement") {
            let screen = fixture.screen.metrics
            let notch = fixture.notch.cgRect
            let notched = fixture.arrangements.first { $0.name == "underCameraFlank" }!
            let flankBite = notched.bite!.cgRect

            // flank -> stacked on a narrow pane, with the same housing position.
            let narrow = PaneLayout.arrangement(
                contentSize: CGSize(width: 300, height: 182), screen: screen,
                bite: CGRect(x: notch.minX - 50, y: flankBite.minY, width: flankBite.width, height: flankBite.height),
                padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("30pt of strip left of the housing collapses to stacked",
                         narrow.mode == .stacked)
            checks.close("stacked body starts below the header row",
                         Double(narrow.bodyRect.maxY),
                         182 - 20 - 32 - 28 - 4, tolerance: 0.5)

            // Left strip fine, right strip too thin.
            let lopsided = PaneLayout.arrangement(
                contentSize: CGSize(width: 320, height: 182), screen: screen,
                bite: CGRect(x: 200, y: flankBite.minY, width: flankBite.width, height: flankBite.height),
                padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("a thin right-hand strip also collapses to stacked",
                         lopsided.mode == .stacked)
            checks.check("…because the dots would not fit",
                         320 - 20 - 375 < 60)

            // Exactly at the thresholds: 90pt left is not "more than 90".
            let atThreshold = PaneLayout.arrangement(
                contentSize: CGSize(width: 700, height: 182), screen: screen,
                bite: CGRect(x: 110, y: flankBite.minY, width: 175, height: 32),
                padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("exactly 90pt of strip left of the housing is not enough",
                         atThreshold.mode == .stacked)
            let justOver = PaneLayout.arrangement(
                contentSize: CGSize(width: 700, height: 182), screen: screen,
                bite: CGRect(x: 110.5, y: flankBite.minY, width: 175, height: 32),
                padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("90.5pt is enough",
                         justOver.mode == .flank)

            // No bite means no flanking, even on a notched screen.
            let noBite = PaneLayout.arrangement(
                contentSize: CGSize(width: 619, height: 182), screen: screen,
                bite: nil, padding: 20, titleHeight: 22, dotsWidth: 25
            )
            checks.check("a pane away from the top edge stacks", noBite.mode == .stacked)
            checks.close("with no bite there is no notch inset",
                         Double(noBite.bodyRect.maxY), 182 - 20 - (22 + 5) - 4, tolerance: 0.5)

            // Flank geometry on a wider pane: the ±10 offsets and the −10 on the
            // title width are v1's, not round numbers.
            let wide = PaneLayout.arrangement(
                contentSize: CGSize(width: 900, height: 182), screen: screen,
                bite: CGRect(x: 300, y: 150, width: 175, height: 32),
                padding: 20, titleHeight: 22, dotsWidth: 25
            )
            checks.check("a wide pane with a housing flanks", wide.mode == .flank)
            checks.rect("flank title: 10pt inside the padding and 10pt clear of the housing",
                        wide.titleRect, CGRect(x: 20, y: 155, width: 270, height: 22), tolerance: 0.5)
            checks.rect("flank dots: hard right, vertically centred on the notch row",
                        wide.dotsRect, CGRect(x: 855, y: 160, width: 25, height: 12), tolerance: 0.5)
            checks.rect("flank body: full width, directly under the housing",
                        wide.bodyRect, CGRect(x: 20, y: 8, width: 860, height: 138), tolerance: 0.5)
            checks.close("flank body top is the notch row less 4pt",
                         Double(wide.bodyRect.maxY), 182 - 32 - 4, tolerance: 0.5)

            // The dots are pinned right when the right strip has room, and pinned
            // to the housing when it does not. Both keep their 12pt height.
            let tightDots = PaneLayout.arrangement(
                contentSize: CGSize(width: 500, height: 182), screen: screen,
                bite: CGRect(x: 150, y: 150, width: 175, height: 32),
                padding: 20, titleHeight: 22, dotsWidth: 60
            )
            checks.check("a narrow right strip still flanks at 130pt",
                         tightDots.mode == .flank)
            checks.check("dots never overlap the housing",
                         tightDots.dotsRect.minX >= 150 + 175 + 10 - 0.5)
            checks.check("dots stay 12pt tall", tightDots.dotsRect.height == 12)

            // The 8pt body bottom cap: padding above 8 is clamped, padding below
            // it is not.
            for padding in [CGFloat(40), 20, 8, 6, 4, 0] {
                let a = PaneLayout.arrangement(
                    contentSize: CGSize(width: 920, height: 170), screen: screen,
                    bite: nil, padding: padding, titleHeight: 23, dotsWidth: 25
                )
                let expectedBottom = min(padding, 8)
                checks.close("padding \(padding): body inset is \(expectedBottom), not \(padding)",
                             Double(a.bodyRect.minY), Double(expectedBottom), tolerance: 0.5)
                checks.close("padding \(padding): body grows to fill the extra room",
                             Double(a.bodyRect.maxY),
                             Double(170 - padding - 28 - 4), tolerance: 0.5)
            }

            // Extreme padding still leaves a body rather than a negative rect.
            let crushed = PaneLayout.arrangement(
                contentSize: CGSize(width: 60, height: 50), screen: screen,
                bite: nil, padding: 20, titleHeight: 23, dotsWidth: 25
            )
            checks.check("a pane smaller than its padding still gets a usable body",
                         crushed.bodyRect.width >= 40 && crushed.bodyRect.height >= 10)
            checks.check("…and a title wide enough to draw",
                         crushed.titleRect.width >= 10)

            // No title: the header row is the dots alone and the body starts at
            // the top inset. Preserved from v1 without argument.
            let untitled = PaneLayout.arrangement(
                contentSize: CGSize(width: 920, height: 170), screen: screen,
                bite: nil, padding: 20, titleHeight: 0, dotsWidth: 5
            )
            checks.rect("untitled: dots get their own 12pt row",
                        untitled.dotsRect, CGRect(x: 895, y: 138, width: 5, height: 12), tolerance: 0.5)
            checks.close("untitled: body starts at the top inset, level with the dots",
                         Double(untitled.bodyRect.maxY), 150, tolerance: 0.5)
        }
    }

    // MARK: - Fixture loading

    private static func loadFixture() -> Fixture? {
        var candidates: [URL] = []
        // #filePath is <repo>/Sources/SpeakEasyChecks/LayoutChecks.swift when this
        // was compiled, so the fixture is found without depending on the working
        // directory. The cwd entry covers a copied build directory.
        let source = URL(fileURLWithPath: #filePath)
        candidates.append(
            source.deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/geometry.json")
        )
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Fixtures/geometry.json")
        )

        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            checks.suite("layout") {
                checks.check("Fixtures/geometry.json exists — looked in \(candidates.map(\.path))", false)
            }
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(Fixture.self, from: data)
        } catch {
            checks.suite("layout") {
                checks.check("Fixtures/geometry.json decodes — \(error)", false)
            }
            return nil
        }
    }
}

// MARK: - Fixture shape

private struct Fixture: Decodable {
    struct Rect: Decodable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct Size: Decodable {
        var width: Double
        var height: Double

        var cgSize: CGSize { CGSize(width: width, height: height) }
    }

    struct Screen: Decodable {
        var frame: Rect
        var visibleFrame: Rect
        var safeAreaTop: Double
        var auxiliaryTopLeft: Rect?
        var auxiliaryTopRight: Rect?

        var metrics: ScreenMetrics {
            ScreenMetrics(
                frame: frame.cgRect,
                visibleFrame: visibleFrame.cgRect,
                safeAreaTop: safeAreaTop,
                auxiliaryTopLeft: auxiliaryTopLeft?.cgRect,
                auxiliaryTopRight: auxiliaryTopRight?.cgRect
            )
        }
    }

    struct Frames: Decodable {
        var bottom: Rect
        var underCamera: Rect
        var bottomClamped: Rect
        var underCameraClamped: Rect
    }

    struct Bites: Decodable {
        var underCamera: Rect?
        var bottom: Rect?
    }

    struct ArrangementCase: Decodable {
        var name: String
        var contentSize: Size
        var padding: Double
        var titleHeight: Double
        var dotsWidth: Double
        var bite: Rect?
        var mode: String
        var titleRect: Rect
        var dotsRect: Rect
        var bodyRect: Rect
    }

    var screen: Screen
    var notch: Rect
    var frames: Frames
    var bites: Bites
    var arrangements: [ArrangementCase]
}
