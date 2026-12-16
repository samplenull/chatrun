import XCTest
@testable import ChatRunCore

final class ShellSyntaxDiagnosticTests: XCTestCase {
    func testReportedLineUsesUTF16AndExcludesLineEnding() throws {
        let script = "# CWD: /tmp\r\necho '🎵'\r\nif )\r\n"
        let diagnostic = ShellSyntaxDiagnostic.fromZsh("zsh:3: parse error near )")
        XCTAssertEqual(diagnostic.line, 3)
        let range = try XCTUnwrap(diagnostic.lineRange(in: script))
        XCTAssertEqual((script as NSString).substring(with: range), "if )")
        XCTAssertEqual(range.location, ("# CWD: /tmp\r\necho '🎵'\r\n" as NSString).length)
    }

    func testUnknownAndOutOfBoundsLocationsAreNotGuessed() {
        XCTAssertNil(ShellSyntaxDiagnostic.fromZsh("zsh: parse error near end of file").lineRange(in: "echo ok"))
        XCTAssertNil(ShellSyntaxDiagnostic.fromZsh("zsh:2: parse error").lineRange(in: "echo ok\n"))
        XCTAssertNil(ShellSyntaxDiagnostic.fromZsh("zsh:2: parse error").lineRange(in: "echo ok\n\n"))
        XCTAssertNil(ShellSyntaxDiagnostic.fromZsh("zsh:999999999999999999999: parse error").line)
    }

    func testActualZshDiagnosticRetainsMessageAndLocation() throws {
        let script = "# CWD: /tmp\necho valid\nif )\necho later"
        let diagnostic = try XCTUnwrap(Context.syntaxDiagnostic(script))
        XCTAssertTrue(diagnostic.message.hasPrefix("Shell syntax:"))
        XCTAssertEqual(diagnostic.line, 3, diagnostic.message)
        let range = try XCTUnwrap(diagnostic.lineRange(in: script))
        XCTAssertEqual((script as NSString).substring(with: range), "if )")
        XCTAssertEqual(Context.syntaxError(script), diagnostic.message)
        XCTAssertNil(Context.syntaxDiagnostic("echo valid"))
    }
}
