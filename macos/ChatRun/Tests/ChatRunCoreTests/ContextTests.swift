import Foundation
import XCTest
@testable import ChatRunCore

final class ContextTests: XCTestCase {
    private var root: URL!
    private var primary: URL!
    private var linked: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        primary = root.appendingPathComponent("primary")
        linked = root.appendingPathComponent("feature tree")
        try FileManager.default.createDirectory(at: primary, withIntermediateDirectories: false)
        try git(["init", "-b", "main"])
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "Initial"])
        try git(["worktree", "add", "-b", "feature", linked.path])
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func git(_ args: [String], in directory: URL? = nil) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", (directory ?? primary!).path] + args
        p.environment = Context.cleanEnvironment
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ContextError("Fixture git failed: \(args)") }
    }

    func testRegisterLinkedResolvesPrimaryAndBranch() throws {
        let project = try Context.register(name: "Demo", selected: linked.path)
        let registry = [Context.alias(project.name): project]
        XCTAssertEqual(project.root, try Context.directory(primary.path))
        let main = try Context.resolve(Headers.parse("# Project: demo\npwd"), projects: registry, chosen: nil)
        XCTAssertEqual(main.path, try Context.directory(primary.path))
        let feature = try Context.resolve(Headers.parse("# Project: DEMO\n# Branch: feature\npwd"), projects: registry, chosen: nil)
        XCTAssertEqual(feature.path, try Context.directory(linked.path))
        let named = try Context.resolve(Headers.parse("# Project: Demo\n# Worktree: feature tree\n# Branch: feature"), projects: registry, chosen: nil)
        XCTAssertEqual(named, feature)
        XCTAssertThrowsError(try Context.resolve(Headers.parse("# Project: Demo\n# Worktree: feature tree\n# Branch: main"), projects: registry, chosen: nil))
        try git(["switch", "-c", "changed"], in: linked)
        XCTAssertThrowsError(try Context.revalidate(feature))
    }

    func testHeaderlessRequiresFreshDirectoryAndSubfolderCannotRegister() throws {
        let headerless = try Headers.parse("pwd")
        XCTAssertThrowsError(try Context.resolve(headerless, projects: [:], chosen: nil))
        XCTAssertEqual(try Context.resolve(headerless, projects: [:], chosen: primary.path).branch, "main")
        let sub = primary.appendingPathComponent("subfolder")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Context.register(name: "Demo", selected: sub.path))
    }

    func testCreateWorktreeIsExplicitAndMatchesHeaders() throws {
        try git(["branch", "next"])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let headers = try Headers.parse("# Project: Demo\n# Worktree: next tree\n# Branch: next")
        let wrong = root.appendingPathComponent("wrong")
        XCTAssertThrowsError(try Context.createWorktree(project: project, headers: headers, destination: wrong.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrong.path))
        let desired = root.appendingPathComponent("next tree")
        let target = try Context.createWorktree(project: project, headers: headers, destination: desired.path)
        XCTAssertEqual(target.path, try Context.directory(desired.path))
        XCTAssertEqual(target.branch, "next")
        XCTAssertThrowsError(try Context.createWorktree(project: project, headers: headers, destination: desired.path))
    }

    func testSyntaxCheckDoesNotExecuteAndAcceptsHeredoc() throws {
        let sentinel = root.appendingPathComponent("must-not-exist")
        try Context.validateScript("touch '" + sentinel.path + "'")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
        try Context.validateScript("cat <<'EOF'\nhello\nEOF")
        XCTAssertThrowsError(try Context.validateScript("if true; then"))
        XCTAssertThrowsError(try Context.validateScript(""))
        XCTAssertThrowsError(try Context.validateScript(String(repeating: "x", count: 60 * 1024 + 1)))
    }

    func testCreateNewBranchFromBaseAndRemoteTrackingRef() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let options = try Context.branchOptions(project: project, branch: "new-branch")
        XCTAssertFalse(options.localExists)
        XCTAssertTrue(options.remotes.isEmpty)
        XCTAssertTrue(options.bases.contains("refs/heads/main"))
        let headers = try Headers.parse("# Project: Demo\n# Worktree: new tree\n# Branch: new-branch")
        let path = root.appendingPathComponent("new tree").path
        XCTAssertThrowsError(try Context.createWorktree(project: project, headers: headers, destination: path))
        let target = try Context.createWorktree(project: project, headers: headers, destination: path, baseRef: "refs/heads/main")
        XCTAssertEqual(target.branch, "new-branch")

        // Model a fetched remote branch without any network operation.
        try git(["remote", "add", "origin", primary.path])
        try git(["update-ref", "refs/remotes/origin/remote-feature", "refs/heads/main"])
        let remoteOptions = try Context.branchOptions(project: project, branch: "remote-feature")
        XCTAssertEqual(remoteOptions.remotes, ["origin"])
        let remoteHeaders = try Headers.parse("# Project: Demo\n# Branch: remote-feature")
        let remoteTarget = try Context.createWorktree(project: project, headers: remoteHeaders,
            destination: root.appendingPathComponent("remote tree").path, remote: "origin")
        XCTAssertEqual(remoteTarget.branch, "remote-feature")
    }

    func testAlfredImportOnlyMergesValidatedAliases() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let state = root.appendingPathComponent("state.json")
        let original: [String: Any] = [
            "projects": [
                "demo": ["name": "Demo", "root": project.root, "common": project.common ?? ""],
                "wrong": ["name": "Wrong", "root": project.root, "common": "/not-the-git-directory"],
                "missing": ["name": "Missing", "root": "/does-not-exist", "common": ""]
            ],
            "drafts": ["malicious": ["text": "touch should-not-run"]],
            "active": "unrelated"
        ]
        let data = try JSONSerialization.data(withJSONObject: original)
        try data.write(to: state)
        let store = ProjectStore(directory: root.appendingPathComponent("native"))
        let plan = try store.previewAlfredImport(from: state, existing: [:])
        XCTAssertEqual(plan.imported, ["Demo"])
        XCTAssertEqual(plan.skipped, 2)
        XCTAssertEqual(plan.projects, ["demo": project])
        XCTAssertEqual(try store.load(), [:])
        try store.save(plan.projects)
        XCTAssertEqual(try store.load(), ["demo": project])
        XCTAssertEqual(try Data(contentsOf: state), data)
        let repeated = try store.previewAlfredImport(from: state, existing: plan.projects)
        XCTAssertTrue(repeated.imported.isEmpty)
        XCTAssertEqual(repeated.skipped, 3)
    }

    func testStoreAndAdvisoryFormats() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let store = ProjectStore(directory: root.appendingPathComponent("data"))
        XCTAssertEqual(try store.load(), [:])
        try store.save(["demo": project])
        XCTAssertEqual(try store.load(), ["demo": project])
        XCTAssertNotNil(Context.formatWarning("{\"ok\": true}"))
        XCTAssertNotNil(Context.formatWarning("https://example.invalid"))
        XCTAssertNotNil(Context.formatWarning("<html>test</html>"))
        XCTAssertNotNil(Context.formatWarning("~~~sh\npwd\n~~~"))
        XCTAssertNil(Context.formatWarning("echo hello"))
    }
}
