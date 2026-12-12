import XCTest
@testable import ChatRunCore

final class ShellHighlightTests: XCTestCase {
    private func items(_ script: String, _ kind: ShellHighlight.Kind) -> [String] {
        ShellHighlight.tokens(in: script).filter { $0.kind == kind }
            .map { (script as NSString).substring(with: $0.range) }
    }

    func testContextCommentsCommandAndFlags() {
        let script = "# Project: ChatRun\ncd \"$HOME/Projects/chatrun\" && git pull --ff-only\n"
        XCTAssertEqual(items(script, .comment), ["# Project: ChatRun"])
        XCTAssertEqual(items(script, .command), ["cd", "git"])
        XCTAssertEqual(items(script, .variable), ["$HOME"])
        XCTAssertEqual(items(script, .option), ["--ff-only"])
        XCTAssertEqual(items(script, .op), ["&&"])
    }

    func testQuotedAndEscapedContent() {
        let script = "echo 'literal $HOME # not a comment' \"👋 $USER\" foo#bar # comment"
        XCTAssertEqual(items(script, .comment), ["# comment"])
        XCTAssertEqual(items(script, .variable), ["$USER"])
        XCTAssertEqual(items(script, .string), ["'literal $HOME # not a comment'", "\"👋 $USER\""])
    }

    func testIncompleteAndOversizedInput() {
        XCTAssertEqual(items("echo \"unterminated", .string), ["\"unterminated"])
        XCTAssertTrue(ShellHighlight.tokens(in: String(repeating: "x", count: 61 * 1024)).isEmpty)
    }
}
