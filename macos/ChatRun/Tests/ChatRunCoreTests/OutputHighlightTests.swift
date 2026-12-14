import Foundation
import XCTest
@testable import ChatRunCore

final class OutputHighlightTests: XCTestCase {
    private func matches(_ text: String, compact: Bool = false) -> [(String, OutputHighlight.Role)] {
        let source = text as NSString
        return OutputHighlight.classify(text, compact: compact).spans.map { (source.substring(with: $0.range), $0.role) }
    }
    func testBuildAndDiagnostics() {
        let log = "Building for debugging...\n[2 / 4] Module\nBuild complete! (3.48 sec)\n/Users/me/é.swift:4:2: error: broken\nwarning: deprecated\nExecuted 4 tests, with 0 failures\n"
        let values = matches(log)
        XCTAssertTrue(values.contains { $0.0 == "[2 / 4]" && $0.1 == .progress })
        XCTAssertTrue(values.contains { $0.0 == "Build complete!" && $0.1 == .success })
        XCTAssertTrue(values.contains { $0.0 == "error:" && $0.1 == .error })
        XCTAssertEqual(OutputHighlight.classify(log).diagnostics.map(\.role), [.error, .warning])
    }
    func testGitStatusAndDiff() {
        let log = "## main...origin/main [ahead 2]\n M Sources/File.swift\nA  New.swift\nUU Conflict.swift\n?? scratch\n 2 files changed, 12 insertions(+), 4 deletions(-)\ndiff --git a/a b/a\n+print(\"error: example\")\n-old\n"
        let values = matches(log)
        XCTAssertTrue(values.contains { $0.0 == "main...origin/main" && $0.1 == .reference })
        XCTAssertTrue(values.contains { $0.0 == " M" && $0.1 == .modified })
        XCTAssertTrue(values.contains { $0.0 == "A " && $0.1 == .addition })
        XCTAssertTrue(values.contains { $0.0 == "12 insertions(+)" && $0.1 == .addition })
        XCTAssertTrue(values.contains { $0.0 == "4 deletions(-)" && $0.1 == .deletion })
        XCTAssertTrue(values.contains { $0.0 == "+print(\"error: example\")" && $0.1 == .addition })
        XCTAssertEqual(OutputHighlight.classify(log).diagnostics.map(\.role), [.error])
    }
    func testGitLogRefs() {
        let values = matches("> 6bfc7a8 (origin/main, origin/HEAD) Merge workspace\n< abc1234 Local commit\n")
        XCTAssertTrue(values.contains { $0.0 == "6bfc7a8" && $0.1 == .detail })
        XCTAssertTrue(values.contains { $0.0 == "abc1234" && $0.1 == .detail })
        XCTAssertTrue(values.contains { $0.0 == "(origin/main, origin/HEAD)" && $0.1 == .reference })
    }
    func testCompactAndFalsePositives() {
        let log = "[Compact · folded output]\n1: 0 warnings\n2–4 ×3: warning: deprecated\n5: /tmp/error.log\n6: 🧪 complete"
        let result = OutputHighlight.classify(log, compact: true)
        XCTAssertEqual(result.diagnostics.count, 1)
        XCTAssertEqual((log as NSString).substring(with: result.diagnostics[0].range), "w")
        XCTAssertTrue(matches(" M not a git status\n").isEmpty)
        XCTAssertTrue(OutputHighlight.classify("0 errors, 0 failures\nerror handling enabled\n").diagnostics.isEmpty)
    }
    func testFailureCountsAndExplicitFailureMarkers() {
        let clean = "Executed 4 tests, with 0 failures (0 unexpected)\n0 errors, 0 warnings\n"
        XCTAssertTrue(OutputHighlight.classify(clean).diagnostics.isEmpty)
        let failed = "Executed 4 tests, with 2 failures\n10 errors\nFAIL: example\nFAILURES!\n"
        XCTAssertEqual(OutputHighlight.classify(failed).diagnostics.map(\.role), [.error, .error, .error, .error])
    }
    func testInstallerDiagnostic() {
        let line = "Target app did not quit; installation refused."
        XCTAssertEqual(OutputHighlight.classify(line).diagnostics.map(\.role), [.error])
    }
    func testXcodeMilestonesAndDiagnosticMessage() {
        let log = """
        SwiftCompile normal arm64 Compiling error.swift /tmp/SRP/error.swift
        ** BUILD SUCCEEDED **
        App installed:
        Application: expires 2026-12-21
        Installing on iPhone...
        • bundleID: com.example.dev
        ERROR: The application failed to launch.
        iOS deployment stopped (exit 1).
        """
        let values = matches(log)
        for value in ["** BUILD SUCCEEDED **", "App installed:"] {
            XCTAssertTrue(values.contains { $0.0 == value && $0.1 == .success }, value)
        }
        XCTAssertTrue(values.contains { $0.0 == "SwiftCompile" && $0.1 == .progress })
        XCTAssertTrue(values.contains { $0.0 == "bundleID" && $0.1 == .reference })
        XCTAssertTrue(values.contains { $0.0 == " The application failed to launch." && $0.1 == .errorMessage })
        XCTAssertEqual(OutputHighlight.classify(log).diagnostics.map(\.role), [.error, .error])
        XCTAssertNil(OutputHighlight.diagnosticRole("SwiftCompile normal arm64 Compiling error.swift"))
        XCTAssertNil(OutputHighlight.diagnosticRole("Migrating: create_accounts"))
        XCTAssertEqual(OutputHighlight.milestoneRole("Application: expires 2026-12-21"), .detail)
        XCTAssertEqual(OutputHighlight.milestoneRole("Ran 8 tests"), .detail)
    }

    func testLongRowsAndUnicodeRanges() {
        let log = String(repeating: "x", count: 5000) + "\n🧪 error: bad\n"
        let result = OutputHighlight.classify(log)
        XCTAssertEqual(result.diagnostics.count, 1)
        XCTAssertEqual((log as NSString).substring(with: result.diagnostics[0].range), "🧪")
    }
}
