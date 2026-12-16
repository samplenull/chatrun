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
                      "# Branch: main", "# Worktree: ~/test", "# Project: A\n# Branch: ",
                      "# CWD:", "# CWD: ~\n# cwd: /tmp", "# Project: A\n# CWD: ~",
                      "# CWD: ~\n# Branch: main", "# CWD: ~\n# Worktree: other"] {
            XCTAssertThrowsError(try Headers.parse(input), input)
        }
    }

    func testWorktreePreparationHeaders() throws {
        let remote = try Headers.parse("# Project: A\n# Branch: next\n# Remote: upstream")
        XCTAssertEqual(remote.remote, "upstream")
        XCTAssertNil(remote.base)
        let base = try Headers.parse("# Project: A\n# Branch: next\n# Base: origin/main")
        XCTAssertEqual(base.base, "origin/main")
        XCTAssertNil(base.remote)
        for input in [
            "# Remote: origin",
            "# Project: A\n# Base: main",
            "# Project: A\n# Remote: origin",
            "# Project: A\n# Branch: next\n# Remote:",
            "# Project: A\n# Branch: next\n# Base:",
            "# Project: A\n# Branch: next\n# Remote: origin\n# remote: upstream",
            "# Project: A\n# Branch: next\n# Base: main\n# base: origin/main",
            "# Project: A\n# Branch: next\n# Remote: origin\n# Base: main",
            "# CWD: ~\n# Remote: origin"
        ] {
            XCTAssertThrowsError(try Headers.parse(input), input)
        }
        XCTAssertNil(try Headers.parse("pwd\n# Remote: ignored").remote)
    }

    func testLiteralCWD() throws {
        let headers = try Headers.parse("# cwd: ~/Some folder/$(literal)\r\npwd\r\n# CWD: ignored")
        XCTAssertEqual(headers.cwd, "~/Some folder/$(literal)")
        XCTAssertNil(headers.project)
        XCTAssertNil(try Headers.parse("pwd\n# CWD: /tmp").cwd)
        XCTAssertEqual(try Headers.parse("# CWD: ~\npwd").cwd, "~")
    }

    func testHeaderlessAndCRLF() throws {
        XCTAssertNil(try Headers.parse("pwd\n# Project: ignored").project)
        XCTAssertEqual(try Headers.parse("# Project: A\r\n# Branch: main\r\npwd").branch, "main")
    }
}
