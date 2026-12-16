import XCTest
@testable import ChatRunCore

final class InputContextPreviewTests: XCTestCase {
    func testBodyEditsReusePreviewAndManualWorktreePlan() throws {
        let original = try Headers.parse("# Project: Example\n# Branch: feature/demo\necho one")
        let target = Target(path: "/tmp/example-demo", common: "/tmp/example/.git", branch: "feature/demo")
        let plan = Context.WorktreePlan(target: target, source: .base("main"))
        let preview = InputContextPreview(headers: original, resolution: .resolved(target, plan), canPrepare: true)

        for body in ["echo two", "echo 'unfinished", "git status\nprintf '\\n'", "# comment\necho three"] {
            let edited = try Headers.parse("# Project: Example\n# Branch: feature/demo\n" + body)
            XCTAssertTrue(preview.isReusable(for: edited, editing: true))
            guard case .resolved(let actual, let retained) = preview.resolution else {
                return XCTFail("Resolved context lost")
            }
            XCTAssertEqual(actual, target)
            XCTAssertEqual(retained, plan)
        }
        XCTAssertFalse(preview.isReusable(for: original, editing: false))
    }

    func testEveryContextHeaderChangeRequiresFreshResolution() throws {
        let original = try Headers.parse("# Project: Example\n# Branch: main\n# Worktree: example\necho one")
        let preview = InputContextPreview(headers: original, resolution: .failed("Missing repository"), canPrepare: false)
        let edits = [
            "# Project: Other\n# Branch: main\n# Worktree: example",
            "# Project: Example\n# Branch: next\n# Worktree: example",
            "# Project: Example\n# Branch: main\n# Worktree: other",
            "# Project: Example\n# Branch: main",
            "# CWD: /tmp"
        ]
        for edit in edits {
            XCTAssertFalse(preview.isReusable(for: try Headers.parse(edit + "\necho one"), editing: true), edit)
        }
        XCTAssertTrue(preview.isReusable(for: original, editing: true))
        XCTAssertFalse(preview.isReusable(for: original, editing: false))
        let directory = InputContextPreview(headers: try Headers.parse("# CWD: /tmp"), resolution: .failed("Missing"), canPrepare: false)
        XCTAssertFalse(directory.isReusable(for: try Headers.parse("# CWD: /var"), editing: true))
    }
}
