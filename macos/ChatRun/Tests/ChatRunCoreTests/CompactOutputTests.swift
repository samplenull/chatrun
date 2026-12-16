import Foundation
import XCTest
@testable import ChatRunCore

final class CompactOutputTests: XCTestCase {
    private let research = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("research/foundation")

    private func scan(_ text: String) throws -> CompactOutput {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try CompactOutput(file: url, runID: UUID())
    }

    private func compact(_ text: String) throws -> String { try scan(text).text }

    func testCompactPresentationThresholds() {
        func policy(_ text: String) -> (offered: Bool, automatic: Bool) {
            CompactOutput.availability(preview: Data(text.utf8), truncated: false)
        }
        XCTAssertFalse(policy("short output").offered)
        XCTAssertFalse(policy(String(repeating: "x\r\n", count: 39)).offered)
        XCTAssertTrue(policy(String(repeating: "x\r\n", count: 40)).offered)
        XCTAssertFalse(policy(String(repeating: "x\r\n", count: 119)).automatic)
        XCTAssertTrue(policy(String(repeating: "x\r\n", count: 120)).automatic)
        XCTAssertTrue(policy(String(repeating: "x\r", count: 120)).automatic)
        XCTAssertTrue(policy(String(repeating: "x", count: 4096)).offered)
        XCTAssertFalse(policy(String(repeating: "x", count: 16383)).automatic)
        XCTAssertTrue(policy(String(repeating: "x", count: 16384)).automatic)
        XCTAssertTrue(CompactOutput.availability(preview: Data(), truncated: true).automatic)
    }

    func testPresentationRequiresUsefulReduction() throws {
        let unique = (0..<162).map { "entry \($0) group \($0 % 3) details" }
        let unchanged = try scan(unique.joined(separator: "\n"))
        XCTAssertEqual(unchanged.totalLines, 162)
        XCTAssertEqual(unchanged.shownLines, 162)
        XCTAssertFalse(unchanged.presentation(truncated: false).offered)
        XCTAssertTrue(unchanged.presentation(truncated: true).offered)
        XCTAssertTrue(unchanged.presentation(truncated: true).automatic)

        let marginal = try scan((unique.dropLast(4) + Array(repeating: "same entry", count: 4)).joined(separator: "\n"))
        XCTAssertEqual(marginal.shownLines, 159)
        XCTAssertFalse(marginal.presentation(truncated: false).offered)

        let moderatelyFolded = try scan((Array(unique.prefix(119)) + Array(repeating: "routine progress repeated", count: 43)).joined(separator: "\n"))
        XCTAssertEqual(moderatelyFolded.shownLines, 120)
        XCTAssertTrue(moderatelyFolded.presentation(truncated: false).offered)
        XCTAssertFalse(moderatelyFolded.presentation(truncated: false).automatic)

        let strong = try scan(Array(repeating: "routine progress repeated", count: 162).joined(separator: "\n"))
        XCTAssertTrue(strong.presentation(truncated: false).offered)
        XCTAssertTrue(strong.presentation(truncated: false).automatic)

        let long = try scan(String(repeating: "x", count: 20000))
        XCTAssertEqual(long.totalLines, long.shownLines)
        XCTAssertTrue(long.presentation(truncated: false).offered)
        XCTAssertTrue(long.presentation(truncated: false).automatic)
    }

    func testSwiftCompilerCrashRetainsCauseAndEarlyFrames() throws {
        // Sanitized reproduction of the Release failure: two long frontend
        // invocations, a verbose RangeText dump, then the actual IRGen frames.
        let command = "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend " +
            String(repeating: "-I /tmp/build/modules ", count: 240)
        let anchors = [
            "Please submit a bug report (https://swift.org/contributing/#reporting-bugs) and include the crash backtrace.",
            "Stack dump:",
            "1.\tApple Swift version 6.4.4 (swiftlang-6.4.4.3.6)",
            "2.\tCompiling with effective version 5.10",
            "3.\tWhile emitting IR SIL function \"refreshContext\".",
            " for expression at [/tmp/main.swift:1148:41 - line:1198:13] RangeText=\"{ [weak self] in",
            "Stack dump without symbol names (ensure you have llvm-symbolizer in your PATH):",
            "0  swift-frontend 0x00000001084d7c74 llvm::sys::PrintStackTrace() + 56",
            "4  swift-frontend 0x00000001027fd1d8 swift::irgen::SingleScalarTypeInfo::storeAsBytes() + 104",
            "Failed frontend command:",
            "error: Build failed"
        ]
        let sourceDump = (0..<50).map { "    let variable\($0) = value\($0 % 3)" }.joined(separator: "\n")
        let frames = (5...21).map { "\($0) swift-frontend 0x00000001029d5718 swift::performIRGeneration() + \($0 * 13)" }.joined(separator: "\n")
        let log = noisyBuild + anchors[0...1].joined(separator: "\n") + "\n0.\tProgram arguments: " + command + "\n" +
            anchors[2...5].joined(separator: "\n") + "\n" + sourceDump + "\n" +
            anchors[6...8].joined(separator: "\n") + "\n" + frames + "\n" +
            anchors[9] + "\n" + command + "\n" + anchors[10]
        let result = try compact(log)
        for anchor in anchors { XCTAssertTrue(result.contains(anchor), anchor) }
        XCTAssertLessThan(result.utf8.count, log.utf8.count)
    }

    func testSuppliedLabelsAndEvidence() throws {
        struct Labels: Decodable {
            struct Fact: Decodable { let anyOfLineNumbers: [Int] }
            struct Fixture: Decodable {
                let file: String
                let lineCount: Int
                let critical: [Fact]
                let useful: [Fact]
            }
            let fixtures: [Fixture]
        }
        let folder = research.appendingPathComponent("fixtures")
        let data = try Data(contentsOf: folder.appendingPathComponent("expected.json"))
        let labels = try JSONDecoder().decode(Labels.self, from: data)
        for fixture in labels.fixtures {
            let file = folder.appendingPathComponent(fixture.file)
            let raw = try Data(contentsOf: file)
            let lines = OutputText.plain(raw).components(separatedBy: "\n")
            let result = try CompactOutput(file: file, runID: UUID()).text
            XCTAssertTrue(result.contains("of \(fixture.lineCount) lines"))
            XCTAssertLessThan(result.utf8.count, raw.count)
            let selected = Set(result.components(separatedBy: "\n"))
            for fact in fixture.critical + fixture.useful {
                XCTAssertTrue(fact.anyOfLineNumbers.contains { selected.contains("\($0): \(lines[$0 - 1])") },
                              "\(fixture.file) missing \(fact.anyOfLineNumbers)")
            }
            XCTAssertEqual(try Data(contentsOf: file), raw)
        }
    }

    func testSwiftTestingAndInterleavedSimulatorResults() throws {
        let url = research.appendingPathComponent("followup/swift-testing.log")
        let swift = try String(contentsOf: url, encoding: .utf8)
        let parallel = """
        Test case 'Cart.testPay()' failed on 'Clone 1 of iPhone 16'
        Test case 'Cart.testPay()' passed on 'Clone 2 of iPhone 16'
        Test session results, code coverage, and logs:
            /tmp/Cart.xcresult
        ** TEST FAILED **
        """
        let result = try compact(swift + parallel + "\n" + noisyBuild)
        for needle in ["Executed 0 tests", "argument code → \"fr\" at Probe.swift:4:5", "→ false",
                       "Test run with 2 tests", "ProbeTests (Swift Testing)", "Clone 1", "Clone 2",
                       "Cart.xcresult", "** TEST FAILED **"] {
            XCTAssertTrue(result.contains(needle), needle)
        }
    }

    // Multiple changing fields prevent accidental coverage by simple counter folding.
    private var noisyBuild: String {
        (0..<5000).map { "SwiftCompile File\($0).swift arm64 target \($0 % 3) " + String(repeating: "x", count: 80) + "\n" }.joined()
    }

    func testWholeLogAndReportIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RunStore(directory: root)
        let target = try Context.inspect(root.path)
        var record = try store.create(script: "echo example", target: target, project: nil)
        record.status = .failed
        record.error = "runner detail"
        record.exitCode = 65
        let diagnostic = """
        Undefined symbols for architecture arm64:
          "_loadCache", referenced from:
            bootstrap in Main.o
        ld: symbol(s) not found for architecture arm64
        Model.swift:8: error: missing symbol
            account.refresh()
            ^~~~~~~
        """
        let raw = Data((noisyBuild + diagnostic + "\n" + noisyBuild + "** BUILD FAILED **").utf8)
        let file = store.logURL(record.id)
        try raw.write(to: file)
        let compact = try CompactOutput(file: file, runID: record.id)
        let standard = try store.report(record)
        let report = try store.report(record, compact: compact)
        XCTAssertTrue(standard.contains("Earlier output omitted"))
        XCTAssertFalse(standard.contains("_loadCache"))
        XCTAssertTrue(report.hasSuffix("[output]\n" + compact.text))
        XCTAssertEqual(report.components(separatedBy: "[output]\n").first, standard.components(separatedBy: "[output]\n").first)
        XCTAssertTrue(report.contains("[status] failed\n[exit code] 65\n[runner error] runner detail"))
        XCTAssertTrue(report.contains("[script]\necho example"))
        XCTAssertFalse(report.contains("[lines "))
        XCTAssertTrue(report.contains("5001: Undefined symbols"))
        XCTAssertTrue(report.contains("** BUILD FAILED **"))
        for line in diagnostic.components(separatedBy: "\n") { XCTAssertTrue(report.contains(line), line) }
        XCTAssertLessThan(compact.text.utf8.count, RunStore.previewLimit)
        XCTAssertEqual(try store.rawOutput(record.id), raw)
        let other = try store.create(script: "other", target: target, project: nil)
        XCTAssertThrowsError(try store.report(other, compact: compact))
    }

    func testConservativeCountersAndIdenticalWarnings() throws {
        let probes = (1...500).map { "probe \($0) returned HTTP \($0 == 340 ? 503 : 200)" }
        let warnings = Array(repeating: "warning: cache worker 17", count: 80) + ["warning: cache worker 18"]
        let result = try compact((probes + warnings).joined(separator: "\n"))
        XCTAssertTrue(result.contains("340: probe 340 returned HTTP 503"))
        XCTAssertTrue(result.contains("501–580 ×80: warning: cache worker 17"))
        XCTAssertTrue(result.contains("581: warning: cache worker 18"))
        XCTAssertTrue(result.contains("339: probe 339"))
        XCTAssertTrue(result.contains("341: probe 341"))
        XCTAssertLessThan(result.utf8.count, 1000)
    }

    func testWarningFloodDoesNotDisplaceMidBuildFailureOrSummary() throws {
        let warnings = (0..<800).map { "File\($0).swift:5: warning: unused value" }
        let problem = [
            "[18/90] Compiling Profile.swift",
            "[19/90] error: signing failed for Widget",
            "    No matching profile",
            "    ^",
            "** ARCHIVE FAILED **"
        ]
        let result = try compact((warnings + problem + warnings).joined(separator: "\n"))
        XCTAssertTrue(result.contains("selected excerpts"))
        for line in problem { XCTAssertTrue(result.contains(line), line) }
        XCTAssertTrue(result.contains("File0.swift"))
        XCTAssertTrue(result.contains("File799.swift"))
    }

    func testOnlyConsecutiveRunsFoldAndNumbersCanChangeWidth() throws {
        let sequence = (93...105).map { "archiving artifact \(String(format: "%02d", $0))" }
        let progress = (1...10).map { "[\($0)/10] Compiling File\($0).swift" }
        let result = try compact((sequence + ["notice", "interlude", "notice"] + progress).joined(separator: "\r"))
        XCTAssertTrue(result.contains("1: archiving artifact 93\n13: archiving artifact 105"))
        XCTAssertTrue(result.contains("14: notice\n15: interlude\n16: notice"))
        XCTAssertTrue(result.contains("17: [1/10] Compiling File1.swift\n26: [10/10] Compiling File10.swift"))
        XCTAssertFalse(result.contains("[lines "))
    }

    func testControlAndUTF8BoundariesAndLongLine() throws {
        let chunk = 64 * 1024
        let osc = "\u{1b}]52;hidden\n" + String(repeating: "x", count: chunk) + "\u{1b}\\"
        let text = String(repeating: "a", count: chunk - 1) + osc + "TAIL\r\n\u{1b}[31merror: café 🥑\u{1b}[0m\rnext"
        let result = try compact(text)
        XCTAssertFalse(result.contains("hidden"))
        XCTAssertFalse(result.contains("\u{1b}"))
        XCTAssertTrue(result.contains("middle of line omitted"))
        XCTAssertTrue(result.contains("TAIL\n2: error: café 🥑\n3: next"))
        let split = String(repeating: "\u{0}", count: chunk - 1) + "🥑\r\nend"
        XCTAssertTrue(try compact(split).contains("1: 🥑\n2: end"))
    }

    func testXcodeDeploymentKeepsEvidenceWithoutFilenameFalsePositive() throws {
        let compiler = """
        SwiftCompile normal arm64 Compiling error.swift /tmp/SRP/error.swift
            cd /tmp/project
            builtin-SwiftPerFileCompile error.swift
        SwiftDriverJobDiscovery normal arm64 Compiling error.swift
        """
        let deployment = """
        ** BUILD SUCCEEDED **
        Application: expires 2026-12-21 08:00 EET (6d 23h remaining)
        Widget: expires 2026-12-21 08:00 EET (6d 23h remaining)
        Installing on iPhone...
        App installed:
        • bundleID: com.example.dev
        • installationURL: file:///tmp/example.app
        • launchServicesIdentifier: unknown
        • databaseUUID: example
        • databaseSequenceNumber: 5160
        • options:
        Launching ExampleDev...
        ERROR: The application failed to launch.
            NSLocalizedFailureReason = Locked
        iOS deployment stopped (exit 1). Unlock the iPhone.
        """
        let result = try compact(noisyBuild + compiler + "\n" + noisyBuild +
            "Executed 8 tests, with 0 failures\n" + noisyBuild + deployment)
        XCTAssertFalse(result.contains("error.swift"))
        XCTAssertFalse(result.contains("[lines "))
        for line in deployment.components(separatedBy: "\n") {
            XCTAssertTrue(result.contains(line), line)
        }
        XCTAssertTrue(result.contains("Executed 8 tests, with 0 failures"))
    }

    func testMixedSuccessfulRunKeepsSectionsAndFinalOutcomesWithoutOrphanOKs() throws {
        // Sanitized reproduction of a long mixed Python/Swift test and install log.
        let section = [
            "From example/repository",
            "Fast-forward",
            "30 files changed, 279 insertions(+), 1420 deletions(-)",
            "=== Remaining non-English text ===",
            "   3 | docs/Guide.md",
            "   2 | Sources/Search.swift",
            "   1 | Tests/IntegrationTests.swift",
            "  24 | Tests/StorageTests.swift"
        ]
        var lines = section
        for i in 0..<350 {
            lines += ["test_case_\(i) (sample.SampleTests.test_case_\(i)) ... routine work \(i % 3)", "ok"]
        }
        lines += [
            "test_resource (sample.SampleTests.test_resource) ... ResourceWarning: unclosed database",
            "ResourceWarning: Enable tracemalloc to get the object allocation traceback",
            "ok",
            "test_rejected_option (sample.SampleTests.test_rejected_option) ... usage: example",
            "example: error: conflicting arguments",
            "ok",
            "Ran 352 tests in 22.820s",
            "",
            "OK"
        ]
        for i in 0..<80 {
            lines += [
                "Test Suite 'Group\(i)' started at 2026-12-16.",
                "Test Case '-[Group\(i) testExample]' started.",
                "Test Case '-[Group\(i) testExample]' passed (0.001 seconds).",
                "Test Suite 'Group\(i)' passed at 2026-12-16.",
                "Executed 1 test, with 0 failures (0 unexpected) in 0.001 seconds"
            ]
        }
        for (name, count) in [("StorageTests", 114), ("MenuTests", 98)] {
            lines += [
                "Test Suite '\(name).xctest' passed at 2026-12-16.",
                "Executed \(count) tests, with 0 failures (0 unexpected) in 0.123 seconds",
                "Test Suite 'All tests' passed at 2026-12-16.",
                "Executed \(count) tests, with 0 failures (0 unexpected) in 0.124 seconds"
            ]
        }
        lines += ["Build complete! (0.70 sec)", "Installed: /tmp/ExampleDev.app"]
        let result = try scan(lines.joined(separator: "\n"))
        XCTAssertTrue(result.text.contains("selected excerpts"))
        for needle in section.dropFirst(2) + [
            "ResourceWarning: unclosed database", "error: conflicting arguments",
            "Ran 352 tests in 22.820s", ": OK", "StorageTests.xctest",
            "Executed 114 tests", "MenuTests.xctest", "Executed 98 tests",
            "Installed: /tmp/ExampleDev.app"
        ] {
            XCTAssertTrue(result.text.contains(needle), needle)
        }
        let selected = result.text.components(separatedBy: "\n")
        XCTAssertLessThanOrEqual(selected.filter { $0.hasSuffix(": ok") }.count, 2)
        XCTAssertLessThan(selected.filter { $0.contains("Executed 1 test,") }.count, 20)
        XCTAssertLessThan(result.shownLines, 180)
    }

    func testShortAcknowledgementsAndExplicitTerminalOKRemainAvailable() throws {
        let short = try compact("first\nok\nsecond\nok")
        XCTAssertTrue(short.contains("2: ok"))
        XCTAssertTrue(short.contains("4: ok"))
        let long = try compact(noisyBuild + "=== Verification ===\nresult: checked\n\nok")
        XCTAssertTrue(long.hasSuffix(": ok"))
        XCTAssertTrue(long.contains("=== Verification ==="))
        XCTAssertTrue(long.contains("result: checked"))
    }

    // These logs are data, not commands: no external process, project,
    // deployment, database, or installed tool is needed to exercise Compact.
    func testDetachedAcknowledgementsDoNotCrowdOutDiagnosticSections() throws {
        for repetitions in [300, 600, 1200] {
            let prefix = (0..<repetitions).map {
                "test_action_\($0) (sample.ActionTests.test_action_\($0)) ... processed batch \($0 % 7)\nok"
            }.joined(separator: "\n")
            let evidence = """
            === Integrity check ===
              records | 462331
              missing | 17
              duplicates | 0
            """
            let log = prefix + "\n" + evidence + "\n\n" + prefix +
                "\nRan \(repetitions * 2) tests in 12.34s\n\nOK\nInstalled: /tmp/Example.app"
            let result = try scan(log)
            XCTAssertTrue(result.text.contains("selected excerpts"))
            for row in evidence.components(separatedBy: "\n") {
                XCTAssertTrue(result.text.contains(row), row)
            }
            XCTAssertTrue(result.text.contains("Ran \(repetitions * 2) tests"))
            XCTAssertTrue(result.text.contains(": OK"))
            XCTAssertFalse(result.text.components(separatedBy: "\n").contains { $0.hasSuffix(": ok") })
            XCTAssertLessThan(result.text.utf8.count, log.utf8.count / 4)
        }
    }

    func testAcknowledgementAfterDiagnosticKeepsItsMeaning() throws {
        let fragment = """
        test_invalid_option (sample.ArgumentTests.test_invalid_option) ... usage: example [-h]
        example: error: conflicting arguments
        ok
        test_resource (sample.ResourceTests.test_resource) ... ResourceWarning: unclosed database
        ResourceWarning: Enable tracemalloc to get the object allocation traceback
        ok
        test_normal (sample.ResourceTests.test_normal) ... routine work
        ok
        """
        let result = try compact(noisyBuild + fragment + "\n" + noisyBuild + "Ran 3 tests in 0.2s\nOK")
        XCTAssertTrue(result.contains("test_invalid_option"))
        XCTAssertTrue(result.contains("error: conflicting arguments"))
        XCTAssertTrue(result.contains("ResourceWarning: unclosed database"))
        XCTAssertTrue(result.contains("ResourceWarning: Enable tracemalloc"))
        XCTAssertEqual(result.components(separatedBy: "\n").filter { $0.hasSuffix(": ok") }.count, 2)
        XCTAssertTrue(result.contains(": OK"))
    }

    func testExplicitSectionCanContainAnAcknowledgementAndEmptySectionDoesNotConsumeTests() throws {
        let fragment = """
        === Database integrity ===
        ok
        === Remaining files ===
        test_example (sample.SampleTests.test_example) ... ok
        test_another (sample.SampleTests.test_another) ... ok
        """
        let result = try compact(noisyBuild + fragment + "\n" + noisyBuild + "Build complete!")
        XCTAssertTrue(result.contains("5001: === Database integrity ===\n5002: ok\n5003: === Remaining files ==="))
        XCTAssertFalse(result.contains("test_example"))
        XCTAssertFalse(result.contains("test_another"))
    }

    func testRepeatedSuccessfulSummariesKeepOuterResultNamesAndFailureCounts() throws {
        let suites = (0..<250).map {
            """
            Test Suite 'Group\($0)' passed at 2026-12-16.
            Executed 2 tests, with 0 failures (0 unexpected) in 0.001 seconds
            """
        }.joined(separator: "\n")
        let result = try compact(noisyBuild + suites + "\n" + """
        Test Suite 'FirstBundle.xctest' passed at 2026-12-16.
        Executed 500 tests, with 0 failures (0 unexpected) in 2.000 seconds
        Test Suite 'All tests' passed at 2026-12-16.
        Executed 500 tests, with 0 failures (0 unexpected) in 2.010 seconds
        """ + "\n" + suites + "\n" + """
        Test Suite 'BrokenGroup' failed at 2026-12-16.
        Executed 2 tests, with 1 failure (0 unexpected) in 0.010 seconds
        Test Suite 'SecondBundle.xctest' failed at 2026-12-16.
        Executed 502 tests, with 1 failure (0 unexpected) in 2.100 seconds
        """ + "\n" + noisyBuild + "** TEST FAILED **")
        for needle in ["FirstBundle.xctest", "All tests", "Executed 500 tests",
                       "BrokenGroup", "Executed 2 tests, with 1 failure",
                       "SecondBundle.xctest", "Executed 502 tests, with 1 failure",
                       "** TEST FAILED **"] {
            XCTAssertTrue(result.contains(needle), needle)
        }
        XCTAssertLessThan(result.components(separatedBy: "\n").filter {
            $0.contains("Executed 2 tests, with 0 failures")
        }.count, 25)
    }

    func testCompactSelectionIsDeterministicAndDoesNotModifyInput() throws {
        let log = noisyBuild + """
        === Migration result ===
        applied: 3
        skipped: 2

        warning: stale index
        """ + "\n" + noisyBuild + "Installed: /tmp/Example.app"
        let first = try scan(log)
        let second = try scan(log)
        XCTAssertEqual(first.text, second.text)
        XCTAssertEqual(first.totalLines, second.totalLines)
        XCTAssertEqual(first.shownLines, second.shownLines)
        XCTAssertTrue(first.text.contains("applied: 3"))
        XCTAssertTrue(first.text.contains("skipped: 2"))
        XCTAssertTrue(first.text.contains("warning: stale index"))
    }

    func testCancellationAndMissingFile() async throws {
        let file = research.appendingPathComponent("fixtures/build-install-success.log")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try CompactOutput(file: file, runID: UUID())
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled read completed")
        } catch is CancellationError {}
        XCTAssertThrowsError(try CompactOutput(file: file.appendingPathComponent("absent"), runID: UUID()))
    }
}
