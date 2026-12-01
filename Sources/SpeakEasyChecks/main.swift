import Foundation

// Suite entry points. Each suite lives in its own file so parallel work never
// touches this one — adding a suite means adding one line to `suites` below.
//
//     swift run SpeakEasyChecks            # everything
//     swift run SpeakEasyChecks cards      # one suite

let suites: [(name: String, run: () -> Void)] = [
    ("cards", CardsChecks.run),
    ("layout", LayoutChecks.run),
    ("pane", PaneChecks.run),
    ("pptx", PowerPointChecks.run),
    ("protocol", ProtocolChecks.run),
    ("render", RenderChecks.run),
    ("store", StoreChecks.run),
]

let only = CommandLine.arguments.dropFirst().first

if let only, !suites.contains(where: { $0.name == only }) {
    let names = suites.map(\.name).joined(separator: ", ")
    print("Unknown suite '\(only)'. Available: \(names)")
    exit(2)
}

for suite in suites where only == nil || only == suite.name {
    suite.run()
}

checks.finish()
