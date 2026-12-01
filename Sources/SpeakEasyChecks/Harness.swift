import Foundation

/// A tiny assertion harness. No XCTest, no dependencies, works with Command
/// Line Tools alone.
///
///     swift run SpeakEasyChecks            # everything
///     swift run SpeakEasyChecks cards      # one suite
public final class Checks {
    public static let shared = Checks()

    private var suiteName = ""
    private var failures: [String] = []
    private var passes = 0

    public func suite(_ name: String, _ body: () -> Void) {
        suiteName = name
        print("\n\(name)")
        body()
    }

    public func check(_ label: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            passes += 1
            print("  ok   \(label)")
        } else {
            failures.append("\(suiteName): \(label)")
            print("  FAIL \(label)")
        }
    }

    public func equal<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
        if actual == expected {
            passes += 1
            print("  ok   \(label)")
        } else {
            failures.append("\(suiteName): \(label)\n         expected \(expected)\n         actual   \(actual)")
            print("  FAIL \(label)  (expected \(expected), got \(actual))")
        }
    }

    public func close(_ label: String, _ actual: Double, _ expected: Double, tolerance: Double = 0.001) {
        if abs(actual - expected) <= tolerance {
            passes += 1
            print("  ok   \(label)")
        } else {
            failures.append("\(suiteName): \(label)\n         expected \(expected) ± \(tolerance)\n         actual   \(actual)")
            print("  FAIL \(label)  (expected \(expected), got \(actual))")
        }
    }

    public func rect(_ label: String, _ actual: CGRect, _ expected: CGRect, tolerance: CGFloat = 0.001) {
        let ok = abs(actual.origin.x - expected.origin.x) <= tolerance
            && abs(actual.origin.y - expected.origin.y) <= tolerance
            && abs(actual.width - expected.width) <= tolerance
            && abs(actual.height - expected.height) <= tolerance
        check("\(label) — \(fmt(actual))", ok)
        if !ok { print("         expected \(fmt(expected))") }
    }

    private func fmt(_ r: CGRect) -> String {
        String(format: "(%.1f, %.1f, %.1f × %.1f)",
               r.origin.x, r.origin.y, r.width, r.height)
    }

    public func finish() -> Never {
        print("\n\(passes) passed, \(failures.count) failed")
        if !failures.isEmpty {
            print("\nFailures:")
            for failure in failures { print("  • \(failure)") }
            exit(1)
        }
        exit(0)
    }
}

public let checks = Checks.shared
