import Foundation
import SpeakEasyLayout

/// Owned by the layout port. Stub until that lands.
enum LayoutChecks {
    static func run() {
        checks.suite("layout") {
            let flat = ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055)
            )
            checks.check("display without a housing has no notch", flat.notchRect == nil)
            checks.check("display without a housing says so", !flat.hasNotch)
        }
    }
}
