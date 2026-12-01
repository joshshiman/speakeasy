import Foundation
import SpeakEasyLayout
import SpeakEasyPane

/// The snap, pinned as arithmetic.
///
/// The first person to use the pane said the snap into the notch position felt
/// "super nice" and then asked for it to be locked down. A feel is a behaviour:
/// release near the target and the pane lands on the target, *exactly*, from
/// whatever direction you came in, every time. So this suite checks the whole
/// contract rather than the arithmetic being approximately right —
/// `PaneGeometry.dropPlan` must return the target's own frame, the ghost must
/// have promised that frame, and a release outside the threshold must not move
/// at all.
///
/// Everything here is pure geometry: no window server, no `NSScreen`, no AppKit
/// window. The fixture is v1's own output on this notched display.
enum PaneChecks {
    static func run() {
        guard let fixture = loadFixture() else { return }
        notchTarget(fixture)
        bottomTarget(fixture)
        threshold(fixture)
        approachDirections(fixture)
        noHousing()
        ghostMatchesRelease(fixture)
    }

    // MARK: - 1. The notch target, exactly

    private static func notchTarget(_ fixture: Fixture) {
        checks.suite("pane — the notch snap") {
            let screen = fixture.screen.metrics
            checks.check("the fixture display has a camera housing", screen.hasNotch)

            let target = fixture.frames.underCamera.cgRect
            let geometry = PaneGeometry(frame: fixture.screen.frame.cgRect, screen: screen)

            checks.rect("this machine's under-camera frame is the fixture's",
                        PaneLayout.underCameraFrame(screen: screen), target)

            // Every one of these releases is inside the threshold and must land
            // on the same frame, to a thousandth of a point.
            let releases: [(String, CGRect)] = [
                ("released on the target", target),
                ("released 1pt inside", target.offsetBy(dx: 0, dy: -1)),
                ("released 20pt below", target.offsetBy(dx: 0, dy: -20)),
                ("released 39pt below", target.offsetBy(dx: 0, dy: -39)),
                ("released 30pt left", target.offsetBy(dx: -30, dy: 0)),
                ("released 30pt right", target.offsetBy(dx: 30, dy: 0)),
                ("released 25pt down-left", target.offsetBy(dx: -25, dy: -25)),
                ("released 1pt past the top edge", target.offsetBy(dx: 0, dy: 1)),
            ]

            for (label, proposed) in releases {
                let plan = geometry.dropPlan(proposed: proposed)
                checks.check("\(label): snaps to the notch", plan.position == .underCamera)
                checks.rect("\(label): lands on the exact notch frame", plan.frame, target)
            }

            // The two properties that make it feel right, rather than merely
            // being the same numbers.
            let plan = geometry.dropPlan(proposed: target.offsetBy(dx: 18, dy: -12))
            checks.close("the snapped pane is flush with the top edge of the display",
                         plan.frame.maxY, screen.frame.maxY)
            if let notch = screen.notchRect {
                checks.close("the snapped pane is centred on the housing",
                             Double(plan.frame.midX), Double(notch.midX))
            } else {
                checks.check("the snapped pane is centred on the housing", false)
            }
            checks.check("the snapped pane is flush on all four sides",
                         plan.frame == target)

            // Exact, not near: v1-derived arithmetic done twice must not drift.
            let a = geometry.dropPlan(proposed: target.offsetBy(dx: 1, dy: 0)).frame
            let b = geometry.dropPlan(proposed: target.offsetBy(dx: -39, dy: 0)).frame
            checks.check("1pt away and 39pt away produce the identical frame", a == b)
        }
    }

    // MARK: - 2. The bottom target

    private static func bottomTarget(_ fixture: Fixture) {
        checks.suite("pane — the bottom snap") {
            let screen = fixture.screen.metrics
            let target = fixture.frames.bottom.cgRect
            let geometry = PaneGeometry(frame: fixture.screen.frame.cgRect, screen: screen)

            checks.rect("this machine's bottom frame is the fixture's",
                        PaneLayout.bottomFrame(screen: screen), target)

            let releases: [(String, CGRect)] = [
                ("released on the target", target),
                ("released 1pt inside", target.offsetBy(dx: 1, dy: 1)),
                ("released 39pt above", target.offsetBy(dx: 0, dy: 39)),
                ("released 39pt below", target.offsetBy(dx: 0, dy: -39)),
                ("released 39pt left", target.offsetBy(dx: -39, dy: 0)),
                ("released 39pt right", target.offsetBy(dx: 39, dy: 0)),
            ]

            for (label, proposed) in releases {
                let plan = geometry.dropPlan(proposed: proposed)
                checks.check("\(label): snaps to the bottom", plan.position == .bottom)
                checks.rect("\(label): lands on the exact bottom frame", plan.frame, target)
            }

            checks.check("the bottom snap grows no notch bite",
                         PaneGeometry(frame: target, screen: screen).bite == nil)
        }
    }

    // MARK: - 3. The threshold

    private static func threshold(_ fixture: Fixture) {
        checks.suite("pane — the snap threshold") {
            let screen = fixture.screen.metrics
            let target = fixture.frames.bottom.cgRect
            let geometry = PaneGeometry(frame: fixture.screen.frame.cgRect, screen: screen)
            let distance = PaneGeometry.snapDistance

            checks.close("the threshold is 40pt", Double(distance), 40, tolerance: 0)

            let onEdge = target.offsetBy(dx: 0, dy: -distance)
            checks.check("releasing exactly on the threshold still snaps",
                         geometry.dropPlan(proposed: onEdge).position == .bottom)

            // One point past it, with room to miss: no snap, and no movement
            // either. A release that quietly slid towards the target would be a
            // snap the outline never advertised.
            let justOutside = target.offsetBy(dx: distance + 1, dy: 0)
            let plan = geometry.dropPlan(proposed: justOutside)
            checks.check("releasing 1pt beyond the threshold does not snap",
                         plan.position == .custom)
            checks.rect("releasing 1pt beyond the threshold does not move the pane",
                        plan.frame, justOutside)
            checks.check("... and it is still where the pointer left it",
                         plan.frame.origin == justOutside.origin)

            // Underneath the bottom target there is no "1pt beyond": the frame is
            // clamped onto the display first, which leaves it exactly 40pt below
            // the target, i.e. still inside the threshold. That is why dragging
            // straight down always lands on the bottom position, and it is a
            // property of the order (clamp, then snap) rather than an accident,
            // so it is pinned here.
            let underFloor = target.offsetBy(dx: 0, dy: -(distance + 1))
            let clampedUnder = geometry.dropPlan(proposed: underFloor)
            checks.check("below the floor, clamping leaves it inside the threshold",
                         clampedUnder.position == .bottom)
            checks.rect("... and it still lands on the bottom target", clampedUnder.frame, target)

            // Dragged off the display: pulled back on, but not snapped.
            let offRight = CGRect(x: screen.frame.maxX - 100, y: 300, width: 619, height: 182)
            let pulled = geometry.dropPlan(proposed: offRight)
            checks.check("a release off the right edge does not snap", pulled.position == .custom)
            checks.close("a release off the right edge is pulled fully on screen",
                         Double(pulled.frame.maxX), Double(screen.frame.maxX))
            checks.close("... and keeps its size",
                         Double(pulled.frame.width), 619, tolerance: 0.001)
        }
    }

    // MARK: - 4. Every approach direction

    private static func approachDirections(_ fixture: Fixture) {
        checks.suite("pane — approach direction") {
            let screen = fixture.screen.metrics
            let geometry = PaneGeometry(frame: fixture.screen.frame.cgRect, screen: screen)
            let target = fixture.frames.bottom.cgRect
            let step: CGFloat = 24

            // The bottom target is 40pt off the screen's floor, so all eight
            // directions are real drags rather than clamped ones.
            let approaches: [(String, CGRect)] = [
                ("from above", target.offsetBy(dx: 0, dy: step)),
                ("from below", target.offsetBy(dx: 0, dy: -step)),
                ("from the left", target.offsetBy(dx: -step, dy: 0)),
                ("from the right", target.offsetBy(dx: step, dy: 0)),
                ("from above-left", target.offsetBy(dx: -step, dy: step)),
                ("from above-right", target.offsetBy(dx: step, dy: step)),
                ("from below-left", target.offsetBy(dx: -step, dy: -step)),
                ("from below-right", target.offsetBy(dx: step, dy: -step)),
            ]

            var frames: [CGRect] = []
            for (label, proposed) in approaches {
                let plan = geometry.dropPlan(proposed: proposed)
                checks.check("\(label): snaps", plan.position == .bottom)
                frames.append(plan.frame)
            }

            checks.check("all eight directions land on the identical frame",
                         frames.allSatisfy { $0 == frames[0] })
            checks.rect("the frame they all land on is the target", frames[0], target)

            // The notch target is flush with the top, so only three of the four
            // compass directions exist; the fourth is off-screen and gets
            // clamped first. It must still land on the target.
            let notch = fixture.frames.underCamera.cgRect
            let notchApproaches: [(String, CGRect)] = [
                ("towards the notch from below", notch.offsetBy(dx: 0, dy: -step)),
                ("towards the notch from the left", notch.offsetBy(dx: -step, dy: 0)),
                ("towards the notch from the right", notch.offsetBy(dx: step, dy: 0)),
                ("past the top edge, pulled back", notch.offsetBy(dx: 0, dy: step)),
            ]
            for (label, proposed) in notchApproaches {
                checks.rect("\(label): lands on the notch frame",
                            geometry.dropPlan(proposed: proposed).frame, notch)
            }
        }
    }

    // MARK: - 5. A display with no housing

    private static func noHousing() {
        checks.suite("pane — a display with no housing") {
            // 1512 × 982 with a 32pt menu bar and no safe area: an external
            // display, the shape v1 shipped against before the notched laptops.
            let screen = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950)
            )
            let geometry = PaneGeometry(frame: CGRect(x: 0, y: 0, width: 619, height: 182), screen: screen)

            checks.check("no housing is detected", !screen.hasNotch)
            checks.check("no notch rect is invented", screen.notchRect == nil)

            // v1: 42% of the width, floored at 560, capped at 820, top edge 8pt
            // below the visible top.
            let expected = CGRect(
                x: screen.frame.midX - (1512 * 0.42) / 2,
                y: screen.visibleFrame.maxY - 150 - 8,
                width: 1512 * 0.42,
                height: 150
            )
            checks.rect("under-camera frame without a housing",
                        PaneLayout.underCameraFrame(screen: screen), expected)
            checks.close("it is 42% of the display wide",
                         Double(PaneLayout.underCameraFrame(screen: screen).width),
                         Double(1512 * 0.42))
            checks.close("its top edge is 8pt below the visible top",
                         Double(PaneLayout.underCameraFrame(screen: screen).maxY),
                         Double(screen.visibleFrame.maxY - 8))
            checks.check("and it never fabricates a notch bite",
                         PaneLayout.notchBite(for: expected, screen: screen) == nil)
            checks.check("the pane's own geometry agrees there is no bite",
                         geometry.bite == nil)

            let snapped = geometry.dropPlan(proposed: expected.offsetBy(dx: 12, dy: 12))
            checks.check("releasing near it snaps to it", snapped.position == .underCamera)
            checks.rect("... onto the same frame", snapped.frame, expected)

            // The floor and the cap, on displays narrower and wider than v1 saw.
            let narrow = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 768)
            )
            let wide = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 3000, height: 1200),
                visibleFrame: CGRect(x: 0, y: 0, width: 3000, height: 1168)
            )
            checks.close("42% of a narrow display is floored at 560",
                         Double(PaneLayout.underCameraFrame(screen: narrow).width), 560)
            checks.close("42% of a wide display is capped at 820",
                         Double(PaneLayout.underCameraFrame(screen: wide).width), 820)
            checks.close("a wide display centres it",
                         Double(PaneLayout.underCameraFrame(screen: wide).midX), 1500)
        }
    }

    // MARK: - 6. The outline promises what the release delivers

    private static func ghostMatchesRelease(_ fixture: Fixture) {
        checks.suite("pane — the ghost is the release") {
            let screen = fixture.screen.metrics
            let geometry = PaneGeometry(frame: fixture.frames.bottom.cgRect, screen: screen)
            let notch = fixture.frames.underCamera.cgRect
            let bottom = fixture.frames.bottom.cgRect

            for (label, proposed) in [
                ("near the notch", notch.offsetBy(dx: 0, dy: -20)),
                ("near the bottom", bottom.offsetBy(dx: 20, dy: 20)),
            ] {
                let plan = geometry.dropPlan(proposed: proposed)
                checks.rect("\(label): the active ghost is the frame the release delivers",
                            plan.ghostFrame(for: plan.position), plan.frame)
                checks.check("\(label): the plan says it kept its promise", plan.keepsItsPromise)
            }

            // Both outlines are always drawn from a target, including the one
            // that is not active, so a free release never leaves a stale frame.
            let free = CGRect(x: 500, y: 300, width: 619, height: 182)
            let plan = geometry.dropPlan(proposed: free)
            checks.check("a free release is .custom", plan.position == .custom)
            checks.rect("the notch outline sits on the notch target",
                        plan.ghostFrame(for: .underCamera), notch)
            checks.rect("the bottom outline sits on the bottom target",
                        plan.ghostFrame(for: .bottom), bottom)
            checks.rect("a free release keeps the frame the pointer left it at",
                        plan.frame, PaneLayout.clamped(free, to: screen))

            // The sweep: every snapped release anywhere on the display must land
            // on the outline that was showing at that moment. This is the check
            // that survives a refactor of either half.
            var snaps = 0
            var broken = 0
            var offTarget = 0
            let width = fixture.frames.bottom.cgRect.width
            let height = fixture.frames.bottom.cgRect.height
            for x in stride(from: screen.frame.minX - 80, through: screen.frame.maxX, by: 37) {
                for y in stride(from: screen.frame.minY - 80, through: screen.frame.maxY, by: 29) {
                    let proposed = CGRect(x: x, y: y, width: width, height: height)
                    let result = geometry.dropPlan(proposed: proposed)
                    guard result.position != .custom else { continue }
                    snaps += 1
                    if !result.keepsItsPromise { broken += 1 }
                    if result.frame != PaneLayout.frame(for: result.position,
                                                        screen: screen,
                                                        savedCustom: nil) {
                        offTarget += 1
                    }
                }
            }
            checks.check("the sweep snapped somewhere (\(snaps) releases)", snaps > 0)
            checks.check("every snapped release landed on the outline it showed (\(snaps) releases)",
                         broken == 0)
            checks.check("every snapped release landed on its target's exact frame",
                         offTarget == 0)
        }
    }

    // MARK: - Fixture loading

    /// `Fixtures/geometry.json`, read the same way `LayoutChecks` reads it: from
    /// the source path, not the working directory.
    private static func loadFixture() -> Fixture? {
        var candidates: [URL] = []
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
            checks.suite("pane") {
                checks.check("Fixtures/geometry.json exists — looked in \(candidates.map(\.path))", false)
            }
            return nil
        }

        do {
            return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        } catch {
            checks.suite("pane") {
                checks.check("Fixtures/geometry.json decodes — \(error)", false)
            }
            return nil
        }
    }
}

// MARK: - The part of the fixture this suite needs

private struct Fixture: Decodable {
    struct Rect: Decodable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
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
    }

    var screen: Screen
    var frames: Frames
}
