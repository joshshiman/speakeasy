// swift-tools-version:5.9
import PackageDescription

// Wave 2 targets. Each layer is a target so its contract can be checked
// without the layer above it existing.
//
//   Model    cards, markdown, PowerPoint import     — no AppKit
//   Layout   screen metrics and placement math      — no AppKit
//   Render   markdown → attributed string, measure  — AppKit, no windows
//   Store    the document, revision, save/load      — no AppKit
//   Pane     the floating window                    — AppKit
//   Protocol the wire contract                      — no AppKit
//
// Checks are an executable rather than a test target on purpose: this machine
// has Command Line Tools and no Xcode, so XCTest and swift-testing are both
// absent. `swift run SpeakEasyChecks` needs nothing but the toolchain.
let package = Package(
    name: "SpeakEasy",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "SpeakEasyModel", targets: ["SpeakEasyModel"]),
        .library(name: "SpeakEasyLayout", targets: ["SpeakEasyLayout"]),
        .library(name: "SpeakEasyRender", targets: ["SpeakEasyRender"]),
        .library(name: "SpeakEasyStore", targets: ["SpeakEasyStore"]),
        .library(name: "SpeakEasyPane", targets: ["SpeakEasyPane"]),
        .library(name: "SpeakEasyProtocol", targets: ["SpeakEasyProtocol"]),
        .executable(name: "speakeasy-native", targets: ["speakeasy-native"]),
        .executable(name: "SpeakEasyChecks", targets: ["SpeakEasyChecks"]),
    ],
    targets: [
        .target(name: "SpeakEasyModel"),
        .target(name: "SpeakEasyLayout"),
        .target(name: "SpeakEasyRender", dependencies: ["SpeakEasyModel"]),
        .target(name: "SpeakEasyStore", dependencies: ["SpeakEasyModel"]),
        .target(
            name: "SpeakEasyPane",
            dependencies: ["SpeakEasyModel", "SpeakEasyLayout", "SpeakEasyRender"]
        ),
        .target(name: "SpeakEasyProtocol", dependencies: ["SpeakEasyModel", "SpeakEasyLayout"]),

        .executableTarget(
            name: "speakeasy-native",
            dependencies: [
                "SpeakEasyModel", "SpeakEasyLayout", "SpeakEasyRender",
                "SpeakEasyStore", "SpeakEasyPane", "SpeakEasyProtocol",
            ]
        ),

        .executableTarget(
            name: "SpeakEasyChecks",
            dependencies: [
                "SpeakEasyModel", "SpeakEasyLayout", "SpeakEasyRender",
                "SpeakEasyStore", "SpeakEasyProtocol", "SpeakEasyPane",
            ]
        ),
    ]
)
