import XCTest
@testable import ChatRunCore

final class HeadersTests: XCTestCase {
    func testLeadingCommentsAndLiteralValues() throws {
        let result = try Headers.parse("""
        #!/bin/zsh
        # ordinary comment
        # Project: Demo
        # Worktree: ~/Projects/feature tree
        # Branch: $(echo literal)
        pwd
        # Branch: ignored
        """)
        XCTAssertEqual(result.project, "Demo")
        XCTAssertEqual(result.worktree, "~/Projects/feature tree")
        XCTAssertEqual(result.branch, "$(echo literal)")
    }

    func testInvalidHeaders() {
        for input in ["# Project:", "# Project: A\n# Project: B",
                      "# Branch: main", "# Worktree: ~/test", "# Project: A\n# Branch: "] {
            XCTAssertThrowsError(try Headers.parse(input), input)
        }
    }

    func testHeaderlessAndCRLF() throws {
        XCTAssertNil(try Headers.parse("pwd\n# Project: ignored").project)
        XCTAssertEqual(try Headers.parse("# Project: A\r\n# Branch: main\r\npwd").branch, "main")
    }
}
