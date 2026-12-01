import Foundation
import SpeakEasyRender

/// Owned by the markdown renderer. Stub until that lands.
enum RenderChecks {
    static func run() {
        checks.suite("render") {
            checks.check("default size is above the floor",
                         RenderStyle().fontSize > RenderStyle().minFontSize)
        }
    }
}
