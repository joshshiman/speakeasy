// swift-tools-version:5.9
import PackageDescription

// Wave 1 targets. The pane target and the helper executable are added in wave 2,
// once the model/layout/render contracts below are green.
//
// Checks are an executable rather than a test target on purpose: this machine has
// Command Line Tools and no Xcode, so XCTest and swift-testing are both absent.
// `swift run SpeakEasyChecks` needs nothing but the toolchain.
let package = Package(
    name: "SpeakEasy",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "SpeakEasyModel", targets: ["SpeakEasyModel"]),
        .library(name: "SpeakEasyLayout", targets: ["SpeakEasyLayout"]),
        .library(name: "SpeakEasyRender", targets: ["SpeakEasyRender"]),
        .library(name: "SpeakEasyProtocol", targets: ["SpeakEasyProtocol"]),
        .executable(name: "SpeakEasyChecks", targets: ["SpeakEasyChecks"]),
    ],
    targets: [
        .target(name: "SpeakEasyModel"),
        .target(name: "SpeakEasyLayout"),
        .target(name: "SpeakEasyRender", dependencies: ["SpeakEasyModel"]),
        .target(name: "SpeakEasyProtocol", dependencies: ["SpeakEasyModel", "SpeakEasyLayout"]),
        .executableTarget(
            name: "SpeakEasyChecks",
            dependencies: ["SpeakEasyModel", "SpeakEasyLayout", "SpeakEasyRender", "SpeakEasyProtocol"]
        ),
    ]
)
