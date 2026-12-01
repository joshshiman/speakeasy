import Foundation
import SpeakEasyStore

/// Owned by the store agent. Stub until the document layer lands.
enum StoreChecks {
    static func run() {
        checks.suite("store") {
            checks.check("store target links", true)
        }
    }
}
