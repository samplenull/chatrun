import XCTest
@testable import ChatRunCore

final class CaptureRunFocusTests: XCTestCase {
    func testCaptureWaitsForValidationAndNeverQueuesReturn() {
        var focus = CaptureRunFocus()
        focus.request()
        XCTAssertFalse(focus.shouldFocus(responder: .neutral, canRun: false))
        XCTAssertEqual(focus.returnAction(responder: .neutral, canRun: false), .blocked)
        XCTAssertTrue(focus.shouldFocus(responder: .neutral, canRun: true))
        XCTAssertEqual(focus.returnAction(responder: .run, canRun: true), .run)
        XCTAssertEqual(focus.returnAction(responder: .neutral, canRun: true), .run)
    }

    func testDeliberateEditingIsNeverOverriddenByLateValidation() {
        var focus = CaptureRunFocus()
        focus.request()
        XCTAssertFalse(focus.shouldFocus(responder: .other, canRun: true))
        XCTAssertEqual(focus.returnAction(responder: .other, canRun: true), .forward)
        focus.cancel()
        XCTAssertFalse(focus.shouldFocus(responder: .neutral, canRun: true))
        XCTAssertEqual(focus.returnAction(responder: .neutral, canRun: true), .forward)
        focus.request()
        XCTAssertTrue(focus.shouldFocus(responder: .neutral, canRun: true))
    }

    func testFocusedRunButtonStillRequiresValidContext() {
        let focus = CaptureRunFocus()
        XCTAssertEqual(focus.returnAction(responder: .run, canRun: true), .run)
        XCTAssertEqual(focus.returnAction(responder: .run, canRun: false), .blocked)
        XCTAssertEqual(focus.returnAction(responder: .other, canRun: true), .forward)
    }
}
