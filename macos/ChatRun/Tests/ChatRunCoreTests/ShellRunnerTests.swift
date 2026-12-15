import XCTest
import Foundation
import Darwin
@testable import ChatRunCore

final class ShellRunnerTests: XCTestCase {
    private var root: URL!
    private var store: RunStore!
    private var target: Target!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chatrun-runner-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        store = try RunStore(directory: root.appendingPathComponent("state"))
        target = try Context.inspect(root.path)
    }

    override func tearDownWithError() throws {
        store = nil
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private final class Observations {
        private let lock = NSLock()
        private var values: [(RunRecord, Data, Bool)] = []
        private var failures: [String] = []
        func append(_ event: ShellRunner.Event) {
            lock.lock(); defer { lock.unlock() }
            switch event {
            case .update(let record, let data, let truncated): values.append((record, data, truncated))
            case .rejected(let reason): failures.append(reason)
            }
        }
        var updates: [(RunRecord, Data, Bool)] { lock.lock(); defer { lock.unlock() }; return values }
        var rejected: [String] { lock.lock(); defer { lock.unlock() }; return failures }
    }

    private func execute(_ script: String, timeout: TimeInterval = 15, useChosenFolder: Bool = true,
                         onEvent: ((ShellRunner.Event) -> Void)? = nil) throws -> (RunRecord, Data, Bool) {
        let finished = expectation(description: "Run completed")
        let observations = Observations()
        let runner = ShellRunner(store: store) { event in
            observations.append(event)
            onEvent?(event)
            switch event {
            case .update(let record, _, _) where !record.status.active: finished.fulfill()
            case .rejected: finished.fulfill()
            default: break
            }
        }
        runner.start(script: script, expected: target, projects: [:], chosen: useChosenFolder ? target.path : nil)
        wait(for: [finished], timeout: timeout)
        guard let result = observations.updates.last, !result.0.status.active else {
            runner.stop()
            throw ContextError("Missing terminal result: \(observations.rejected)")
        }
        return result
    }

    func testRunWithExplicitCWDAndDefaultHome() throws {
        let (explicit, _, _) = try execute("# CWD: " + root.path + "\npwd -P", useChosenFolder: false)
        XCTAssertEqual(explicit.status, .succeeded, explicit.error ?? "")
        XCTAssertNil(explicit.project)
        XCTAssertEqual(explicit.target, target)
        XCTAssertTrue(OutputText.plain(try store.rawOutput(explicit.id)).contains(target.path))

        target = try Context.inspect(FileManager.default.homeDirectoryForCurrentUser.path)
        let (home, _, _) = try execute("pwd -P", useChosenFolder: false)
        XCTAssertEqual(home.status, .succeeded, home.error ?? "")
        XCTAssertNil(home.project)
        XCTAssertEqual(home.target, target)
        XCTAssertTrue(OutputText.plain(try store.rawOutput(home.id)).contains(target.path))
    }

    func testRunPreparesWorktreeBeforeShellAndLogsPreparation() throws {
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        func git(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path] + args
            process.environment = Context.cleanEnvironment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        try git(["init", "-b", "main"])
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Initial"])
        try git(["branch", "feature"])
        let project = try Context.register(name: "Demo", selected: repo.path)
        let script = "# Project: Demo\n# Branch: feature\npwd\nprintf 'prepared shell ran\\n'"
        let headers = try Headers.parse(script)
        let plan = try Context.planWorktree(project: project, headers: headers)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.target.path))
        let finished = expectation(description: "Prepared run completed")
        let observations = Observations()
        let runner = ShellRunner(store: store) { event in
            observations.append(event)
            switch event {
            case .update(let record, _, _) where !record.status.active: finished.fulfill()
            case .rejected: finished.fulfill()
            default: break
            }
        }
        runner.start(script: script, expected: plan.target, projects: ["demo": project], chosen: nil, preparation: plan)
        wait(for: [finished], timeout: 20)
        let record = try XCTUnwrap(observations.updates.last?.0)
        XCTAssertEqual(record.status, .succeeded, record.error ?? "")
        XCTAssertEqual(record.target, plan.target)
        let raw = OutputText.plain(try store.rawOutput(record.id))
        XCTAssertTrue(raw.contains("Preparing workspace:"))
        XCTAssertTrue(raw.contains("Workspace ready:"))
        XCTAssertTrue(raw.contains(plan.target.path + "\nprepared shell ran"))

        // A failed preparation must record the failure without launching the script.
        try git(["remote", "add", "origin", root.appendingPathComponent("missing-remote").path])
        let failedScript = "# Project: Demo\n# Branch: missing\nprintf 'must not launch\\n'"
        let failedPlan = try Context.planWorktree(project: project, headers: Headers.parse(failedScript))
        let failed = expectation(description: "Preparation failure recorded")
        let failedObservations = Observations()
        let failedRunner = ShellRunner(store: store) { event in
            failedObservations.append(event)
            switch event {
            case .update(let record, _, _) where !record.status.active: failed.fulfill()
            case .rejected: failed.fulfill()
            default: break
            }
        }
        failedRunner.start(script: failedScript, expected: failedPlan.target, projects: ["demo": project],
                           chosen: nil, preparation: failedPlan)
        wait(for: [failed], timeout: 20)
        let failedRecord = try XCTUnwrap(failedObservations.updates.last?.0)
        XCTAssertEqual(failedRecord.status, .failed)
        XCTAssertNil(failedRecord.exitCode)
        XCTAssertTrue(failedRecord.error?.contains("Git fetch failed") == true)
        XCTAssertFalse(OutputText.plain(try store.rawOutput(failedRecord.id)).contains("must not launch"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedPlan.target.path))
    }

    func testLoginShellPreservesMultilineCwdStderrAndExitCode() throws {
        let script = """
        value='hello world'
        printf '%s\\n' "$value"
        pwd
        printf 'stderr\\n' >&2
        exit 7
        printf 'not reached\\n'
        """
        let (record, _, _) = try execute(script)
        XCTAssertEqual(record.status, .failed, record.error ?? "")
        XCTAssertEqual(record.exitCode, 7)
        XCTAssertEqual(record.target, target)
        let output = String(decoding: try store.rawOutput(record.id), as: UTF8.self)
        XCTAssertTrue(output.contains("hello world\n"))
        XCTAssertTrue(output.contains(target.path + "\n"))
        XCTAssertTrue(output.contains("stderr\n"))
        XCTAssertFalse(output.contains("not reached"))
        XCTAssertEqual(try store.script(record.id), script)
        XCTAssertEqual(store.history().first, record)
        let report = try store.report(record)
        XCTAssertTrue(report.contains("[status] failed\n[exit code] 7"))
        XCTAssertTrue(report.contains("[script]\n" + script))
        XCTAssertTrue(report.contains("[output]\n"))
    }

    func testPipefailStopsFollowingLine() throws {
        let (record, _, _) = try execute("false | true\nprintf 'must not run\\n'")
        XCTAssertEqual(record.status, .failed, record.error ?? "")
        XCTAssertNotEqual(record.exitCode, 0)
        XCTAssertFalse(String(decoding: try store.rawOutput(record.id), as: UTF8.self).contains("must not run"))
    }

    func testLargeOutputPreviewBoundAndFullLog() throws {
        let (record, preview, truncated) = try execute("/usr/bin/head -c 150000 /dev/zero | /usr/bin/tr '\\0' x\nprintf 'TAIL'")
        XCTAssertEqual(record.status, .succeeded, record.error ?? "")
        let full = try store.rawOutput(record.id)
        XCTAssertGreaterThanOrEqual(full.count, 150004)
        XCTAssertTrue(full.suffix(4) == Data("TAIL".utf8))
        XCTAssertTrue(truncated)
        XCTAssertEqual(preview.count, RunStore.previewLimit)
        XCTAssertEqual(preview, try store.preview(record.id))
        XCTAssertTrue(try store.report(record).contains("Earlier output omitted"))
    }

    func testStreamingOutputArrivesBeforeTerminalStatus() throws {
        let streamed = expectation(description: "Intermediate output")
        let lock = NSLock()
        var observed = false
        let (record, _, _) = try execute("printf 'first\\n'\nsleep 1\nprintf 'last\\n'") { event in
            guard case .update(let record, let data, _) = event, record.status.active,
                  OutputText.plain(data).contains("first\n") else { return }
            lock.lock()
            if !observed { observed = true; streamed.fulfill() }
            lock.unlock()
        }
        wait(for: [streamed], timeout: 1)
        XCTAssertEqual(record.status, .succeeded)
        XCTAssertTrue(OutputText.plain(try store.rawOutput(record.id)).contains("last\n"))
    }

    func testStopEscalatesOwnProcessGroup() throws {
        let ready = expectation(description: "Child group started")
        let finished = expectation(description: "Cancelled")
        let observations = Observations()
        let lock = NSLock()
        var sawReady = false
        let runner = ShellRunner(store: store) { event in
            observations.append(event)
            switch event {
            case .update(let record, let data, _):
                if !record.status.active { finished.fulfill() }
                else if OutputText.plain(data).contains("started\n") {
                    lock.lock()
                    if !sawReady { sawReady = true; ready.fulfill() }
                    lock.unlock()
                }
            case .rejected: finished.fulfill()
            }
        }
        // A real external POSIX shell replaces zsh and sets its own TERM
        // disposition before announcing readiness; zsh's wait/trap behavior
        // must not turn this into a test of shell-specific wait semantics.
        runner.start(script: """
        exec /bin/sh -c 'trap "" TERM; printf "started\\n"; /bin/sleep 30; printf "not reached\\n"'
        """,
                     expected: target, projects: [:], chosen: target.path)
        wait(for: [ready], timeout: 8)
        runner.stop()
        wait(for: [finished], timeout: 8)
        guard let final = observations.updates.last?.0 else { return XCTFail("No run result") }
        XCTAssertEqual(final.status, .cancelled, final.error ?? "")
        XCTAssertEqual(final.exitCode, 137)
        XCTAssertFalse(OutputText.plain(try store.rawOutput(final.id)).contains("not reached"))
    }

    func testGracefulStopWithExitedGroupLeader() throws {
        let ready = expectation(description: "Shell ready")
        let done = expectation(description: "Shell stopped")
        let observations = Observations()
        let lock = NSLock()
        var sawReady = false
        let runner = ShellRunner(store: store) { event in
            observations.append(event)
            switch event {
            case .update(let record, let data, _):
                if !record.status.active { done.fulfill() }
                else if OutputText.plain(data).contains("ready\n") {
                    lock.lock()
                    if !sawReady { sawReady = true; ready.fulfill() }
                    lock.unlock()
                }
            case .rejected: done.fulfill()
            }
        }
        runner.start(script: """
        exec /bin/sh -c 'trap "exit 143" TERM; printf "ready\\n"; /bin/sleep 30; printf "not reached\\n"'
        """, expected: target, projects: [:], chosen: target.path)
        wait(for: [ready], timeout: 8)
        runner.stop()
        wait(for: [done], timeout: 8)
        let final = try XCTUnwrap(observations.updates.last?.0)
        XCTAssertEqual(final.status, .cancelled, final.error ?? "")
        XCTAssertEqual(final.exitCode, 143)
        XCTAssertFalse(OutputText.plain(try store.rawOutput(final.id)).contains("not reached"))
    }

    func testRejectedContextCannotCreateHistoryOrExecute() throws {
        let sentinel = root.appendingPathComponent("sentinel")
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let finished = expectation(description: "Rejected")
        let observations = Observations()
        let runner = ShellRunner(store: store) { event in
            observations.append(event)
            if case .rejected = event { finished.fulfill() }
        }
        runner.start(script: "touch '\(sentinel.path)'", expected: target, projects: [:], chosen: other.path)
        wait(for: [finished], timeout: 8)
        XCTAssertEqual(observations.rejected.count, 1)
        XCTAssertTrue(store.history().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
    }

    func testRepeatRunStoresSeparateImmutableRecords() throws {
        let script = "printf 'repeat\\n'"
        let (first, _, _) = try execute(script)
        let (second, _, _) = try execute(script)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        XCTAssertEqual(store.history().count, 2)
        XCTAssertEqual(try store.script(first.id), script)
        XCTAssertEqual(try store.script(second.id), script)
    }

    func testInterruptedRecoveryAndExclusiveStore() throws {
        let directory = root.appendingPathComponent("state")
        XCTAssertThrowsError(try RunStore(directory: directory))
        let record = try store.create(script: "pwd", target: target, project: nil)
        store = nil
        store = try RunStore(directory: directory)
        let recovered = try XCTUnwrap(store.history().first)
        XCTAssertEqual(recovered.id, record.id)
        XCTAssertEqual(recovered.status, .interrupted)
        XCTAssertNil(recovered.exitCode)
        XCTAssertNotNil(recovered.error)
    }

    func testANSIIsPresentationOnlyAndUnsafeSequencesAreDiscarded() {
        let bytes = Data("a\u{1b}[31mred\u{1b}[0m plain\u{1b}]52;c;dGVzdA==\u{7}\u{1b}[2J\r\nend".utf8)
        XCTAssertEqual(OutputText.plain(bytes), "ared plain\nend")
        let spans = OutputText.spans(bytes)
        XCTAssertEqual(spans.first(where: { $0.text == "red" })?.color, .indexed(1))
        XCTAssertEqual(OutputText.plain(Data("\u{1b}[38;2;10;20;30mRGB\u{1b}[mreset".utf8)), "RGBreset")
    }
}
