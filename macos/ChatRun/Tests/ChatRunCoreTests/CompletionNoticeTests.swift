import XCTest
@testable import ChatRunCore

final class CompletionNoticeTests: XCTestCase {
    func testOnlyLongInactiveOptedInTerminalRunsNotify() {
        func notice(_ status: RunRecord.Status = .succeeded, duration: TimeInterval? = 10,
                    enabled: Bool = true, workspaceActive: Bool = false) -> CompletionNotice? {
            CompletionNotice.make(status: status, duration: duration, exitCode: 0,
                                  enabled: enabled, workspaceActive: workspaceActive)
        }
        XCTAssertNotNil(notice())
        XCTAssertNil(notice(duration: 9.99))
        XCTAssertNil(notice(duration: nil))
        XCTAssertNil(notice(duration: .infinity))
        XCTAssertNil(notice(enabled: false))
        XCTAssertNil(notice(workspaceActive: true))
        for status in [RunRecord.Status.starting, .running, .cancelling, .cancelled] {
            XCTAssertNil(notice(status))
        }
    }

    func testOutcomeTitlesAndExitCode() throws {
        let success = try XCTUnwrap(CompletionNotice.make(status: .succeeded, duration: 12,
            exitCode: 0, enabled: true, workspaceActive: false))
        let failure = try XCTUnwrap(CompletionNotice.make(status: .failed, duration: 12,
            exitCode: 7, enabled: true, workspaceActive: false))
        let interrupted = try XCTUnwrap(CompletionNotice.make(status: .interrupted, duration: 12,
            exitCode: nil, enabled: true, workspaceActive: false))
        XCTAssertEqual(success.title, "Command completed")
        XCTAssertEqual(failure.title, "Command failed")
        XCTAssertEqual(interrupted.title, "Command interrupted")
        XCTAssertTrue(failure.body.contains("Exit 7"))
        XCTAssertFalse(interrupted.body.contains("Exit"))
    }
}
