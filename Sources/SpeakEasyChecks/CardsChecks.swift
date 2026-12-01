import Foundation
import SpeakEasyModel

/// Owned by the cards/markdown layer. Stub until that lands.
enum CardsChecks {
    static func run() {
        checks.suite("cards") {
            checks.check("deck starts empty", Deck().cards.isEmpty)
        }
    }
}
