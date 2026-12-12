import XCTest
import Foundation
@testable import ChatRunCore

final class LogHighlightsTests: XCTestCase {
    private func plan(_ text: String, failed: Bool = true) throws -> LogHighlights.Plan {
        guard case .ready(let plan) = LogHighlights.prepare(Data(text.utf8), failed: failed) else {
            throw ContextError("Expected long-output analysis plan.")
        }
        return plan
    }

    func testShortAndOversizedLogsDoNotInvokeAnalysis() {
        if case .short = LogHighlights.prepare(Data("ok\n".utf8), failed: false) {} else {
            XCTFail("Short output should be skipped")
        }
        if case .tooLarge = LogHighlights.prepare(Data(repeating: 65, count: LogHighlights.maximumBytes + 1), failed: false) {} else {
            XCTFail("Oversized output should be skipped")
        }
    }

    func testDiagnosticsAndTestSummarySurviveWithoutModel() throws {
        let progress = (1...125).map { "[\($0)/125] Compiling" }
        let tail = [
            "Some surrounding context",
            "/tmp/Tests.swift:147: error: XCTAssertEqual failed: expected cancelled",
            "source line",
            "     ^",
            "Test Case '-[Suite testStop]' failed (2.269 seconds).",
            "Executed 22 tests, with 3 failures (0 unexpected)",
            "Build halted"
        ]
        let plan = try plan((progress + tail).joined(separator: "\n"))
        let selected = plan.selected([])
        XCTAssertTrue(selected.contains { $0.text.contains("XCTAssertEqual failed") })
        XCTAssertTrue(selected.contains { $0.text == "     ^" })
        XCTAssertTrue(selected.contains { $0.text.contains("Executed 22 tests") })
        XCTAssertTrue(selected.count < plan.lines.count / 2)
        XCTAssertEqual(selected.map(\.number), selected.map(\.number).sorted())
    }

    func testModelIDsCannotInventOrSelectOutsideChunk() throws {
        let input = (1...150).map { "Interesting candidate \($0)" }.joined(separator: "\n")
        let plan = try plan(input, failed: false)
        let chunk = try XCTUnwrap(plan.chunks.first)
        let valid = try XCTUnwrap(chunk.first)
        let verified = plan.verifiedIDs([valid.number, valid.number, -1, 99999], in: chunk)
        XCTAssertEqual(verified, [valid.number])
        XCTAssertTrue(plan.selected(verified).contains(valid))
        XCTAssertFalse(plan.selected(verified).contains { $0.number == 99999 })
        XCTAssertLessThanOrEqual(plan.chunks.count, LogHighlights.maximumChunks)
        XCTAssertTrue(plan.chunks.allSatisfy { $0.map(\.numbered).joined(separator: "\n").utf8.count <= 3000 })
    }

    func testANSIAndFailureTailArePreservedAsSafeOriginalText() throws {
        let lines = (1...101).map { "noise \($0)" } + ["\u{1b}[31mUnexpected result\u{1b}[0m", "last line"]
        let plan = try plan(lines.joined(separator: "\n"))
        XCTAssertTrue(plan.selected([]).contains { $0.text == "Unexpected result" })
        XCTAssertTrue(plan.selected([]).contains { $0.text == "last line" })
        XCTAssertFalse(plan.selected([]).contains { $0.text.contains("\u{1b}") })
    }
}
