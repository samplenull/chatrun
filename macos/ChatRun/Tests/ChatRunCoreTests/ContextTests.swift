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

    func testHeaderlessDefaultsToHomeAndSubfolderCannotRegister() throws {
        let headerless = try Headers.parse("pwd")
        let home = try Context.inspect(FileManager.default.homeDirectoryForCurrentUser.path)
        XCTAssertEqual(try Context.resolve(headerless, projects: [:], chosen: nil), home)
        XCTAssertEqual(try Context.resolve(headerless, projects: [:], chosen: primary.path).branch, "main")
        let sub = primary.appendingPathComponent("subfolder")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Context.register(name: "Demo", selected: sub.path))
    }

    func testExplicitDirectoryAndLiteralPathValidation() throws {
        let home = try Context.inspect(FileManager.default.homeDirectoryForCurrentUser.path)
        XCTAssertEqual(try Context.resolve(Headers.parse("# CWD: ~"), projects: [:], chosen: primary.path), home)
        let folder = root.appendingPathComponent("space $(literal)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let explicit = try Headers.parse("# CWD: " + folder.path)
        let resolved = try Context.resolve(explicit, projects: [:], chosen: primary.path)
        XCTAssertEqual(resolved.path, try Context.directory(folder.path))
        XCTAssertNil(resolved.branch)
        XCTAssertNil(resolved.common)
        XCTAssertEqual(try Context.resolve(Headers.parse("# CWD: " + linked.path), projects: [:], chosen: nil).branch, "feature")
        let file = root.appendingPathComponent("file")
        try Data().write(to: file)
        for path in ["relative/path", root.appendingPathComponent("missing").path, file.path] {
            XCTAssertThrowsError(try Context.resolve(Headers.parse("# CWD: " + path), projects: [:], chosen: nil), path)
        }
        try FileManager.default.removeItem(at: folder)
        XCTAssertThrowsError(try Context.revalidate(resolved))
    }

    func testReplayUsesSavedDirectoryAndRejectsChangedGitContext() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let registry = ["demo": project]
        let headers = try Headers.parse("# Project: Demo\n# Branch: feature")
        let saved = try Context.resolve(headers, projects: registry, chosen: nil)
        XCTAssertEqual(try Context.resolveSavedTarget(headers, projects: registry, target: saved), saved)
        XCTAssertThrowsError(try Context.resolveSavedTarget(Headers.parse("# Project: Demo"), projects: registry, target: saved))
        XCTAssertThrowsError(try Context.resolveSavedTarget(headers, projects: [:], target: saved))
        let plain = try Headers.parse("pwd")
        let folder = try Context.inspect(root.path)
        XCTAssertEqual(try Context.resolveSavedTarget(plain, projects: registry, target: folder), folder)
        try git(["switch", "-c", "changed"], in: linked)
        XCTAssertThrowsError(try Context.resolveSavedTarget(headers, projects: registry, target: saved))
        XCTAssertThrowsError(try Context.resolveSavedTarget(plain, projects: registry, target: saved))
    }

    func testContextPreviewDoesNotPrepareReplacementForSavedTarget() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let registry = ["demo": project]
        let headers = try Headers.parse("# Project: Demo\n# Branch: feature")
        let saved = try Context.resolve(headers, projects: registry, chosen: nil)
        guard case .resolved(let target, let plan) = Context.preview(headers, projects: registry, chosen: nil, savedTarget: saved) else {
            return XCTFail("Expected saved target")
        }
        XCTAssertEqual(target, saved)
        XCTAssertNil(plan)
        try git(["switch", "-c", "changed"], in: linked)
        guard case .failed = Context.preview(headers, projects: registry, chosen: nil, savedTarget: saved) else {
            return XCTFail("Saved replay must not prepare a replacement")
        }
        guard case .resolved(_, let replacement) = Context.preview(headers, projects: registry, chosen: nil, savedTarget: nil) else {
            return XCTFail("Normal preview should offer preparation")
        }
        XCTAssertNotNil(replacement)
        XCTAssertNil(Context.syntaxError("pwd"))
        XCTAssertNotNil(Context.syntaxError("if true; then"))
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

    func testAutomaticWorktreePlanIsReadOnlyAndRejectsChangedDestination() throws {
        try git(["branch", "next"])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let headers = try Headers.parse("# Project: Demo\n# Worktree: next tree\n# Branch: next")
        let plan = try Context.planWorktree(project: project, headers: headers)
        XCTAssertEqual(plan.source, .local)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.target.path))
        XCTAssertFalse(try Context.worktrees(project.root).contains { $0.branch == "next" })
        XCTAssertThrowsError(try Context.prepareWorktree(plan, project: project, headers: headers, cancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.target.path))

        try FileManager.default.createDirectory(atPath: plan.target.path, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Context.prepareWorktree(plan, project: project, headers: headers))
        try FileManager.default.removeItem(atPath: plan.target.path)
        XCTAssertEqual(try Context.prepareWorktree(plan, project: project, headers: headers), plan.target)
        XCTAssertEqual(try Context.resolve(headers, projects: ["demo": project], chosen: nil), plan.target)
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: headers))
    }

    func testFetchPlanNeverGuessesBaseAndCanFetchNewRemoteBranch() throws {
        let origin = root.appendingPathComponent("origin")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: false)
        try git(["init", "--bare"], in: origin)
        try git(["remote", "add", "origin", origin.path])
        try git(["push", "origin", "main:refs/heads/remote-feature"])
        // Delete the locally cached ref so the plan must fetch on Run.
        try git(["update-ref", "-d", "refs/remotes/origin/remote-feature"])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let headers = try Headers.parse("# Project: Demo\n# Branch: remote-feature")
        let plan = try Context.planWorktree(project: project, headers: headers)
        XCTAssertEqual(plan.source, .fetch("origin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.target.path))
        XCTAssertTrue(try Context.availableTrackingRemotes(project: project, branch: "remote-feature").isEmpty)
        XCTAssertEqual(try Context.prepareWorktree(plan, project: project, headers: headers), plan.target)

        let missing = try Headers.parse("# Project: Demo\n# Branch: absent")
        let missingPlan = try Context.planWorktree(project: project, headers: missing)
        XCTAssertThrowsError(try Context.prepareWorktree(missingPlan, project: project, headers: missing))
        XCTAssertFalse(try Context.branchOptions(project: project, branch: "absent").localExists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPlan.target.path))
        try git(["remote", "add", "other", origin.path])
        XCTAssertEqual(try Context.planWorktree(project: project, headers: missing).source, .fetch("origin"))
        try git(["remote", "rename", "origin", "fork"])
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: missing))
        try git(["config", "--local", "checkout.defaultRemote", "fork"])
        XCTAssertEqual(try Context.planWorktree(project: project, headers: missing).source, .fetch("fork"))
    }

    func testForkPreviewFetchesUncachedOriginBranchAndTracksIt() throws {
        for name in ["origin", "upstream"] {
            let remote = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: false)
            try git(["init", "--bare"], in: remote)
            try git(["remote", "add", name, remote.path])
        }
        try git(["push", "origin", "main:refs/heads/remote-feature"])
        try git(["update-ref", "-d", "refs/remotes/origin/remote-feature"])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let headers = try Headers.parse("# Project: Demo\n# Worktree: remote tree\n# Branch: remote-feature")
        guard case .resolved(let target, let pending?) = Context.preview(
            headers, projects: ["demo": project], chosen: nil, savedTarget: nil) else {
            return XCTFail("Fork should offer automatic preparation")
        }
        XCTAssertEqual(pending.source, .fetch("origin"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(try Context.availableTrackingRemotes(project: project, branch: "remote-feature").isEmpty)
        XCTAssertFalse(try Context.branchOptions(project: project, branch: "remote-feature").localExists)

        // Even a cached upstream ref must not override the default origin.
        try git(["push", "upstream", "main:refs/heads/remote-feature"])
        XCTAssertEqual(try Context.planWorktree(project: project, headers: headers).source, .fetch("origin"))
        let override = try Headers.parse("# Project: Demo\n# Branch: remote-feature\n# Remote: upstream")
        XCTAssertEqual(try Context.planWorktree(project: project, headers: override).source, .tracking("upstream"))
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: override, source: .fetch("origin")))

        XCTAssertEqual(try Context.prepareWorktree(pending, project: project, headers: headers), target)
        try git(["config", "--get-regexp", "^branch\\.remote-feature\\.remote$", "^origin$"])
        try git(["config", "--get-regexp", "^branch\\.remote-feature\\.merge$", "^refs/heads/remote-feature$"])
        XCTAssertEqual(try Context.inspect(primary.path).branch, "main")
    }

    func testExplicitRemoteAndBaseAndPreferredRemote() throws {
        try git(["remote", "add", "origin", primary.path])
        try git(["remote", "add", "upstream", primary.path])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let headers = try Headers.parse("# Project: Demo\n# Branch: new")
        XCTAssertEqual(try Context.planWorktree(project: project, headers: headers).source, .fetch("origin"))
        try git(["config", "--local", "checkout.defaultRemote", "upstream"])
        XCTAssertEqual(try Context.planWorktree(project: project, headers: headers).source, .fetch("upstream"))
        let remote = try Headers.parse("# Project: Demo\n# Branch: new\n# Remote: origin")
        XCTAssertEqual(try Context.planWorktree(project: project, headers: remote).source, .fetch("origin"))
        let unknown = try Headers.parse("# Project: Demo\n# Branch: new\n# Remote: unknown")
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: unknown))
        let base = try Headers.parse("# Project: Demo\n# Branch: new\n# Base: main")
        let plan = try Context.planWorktree(project: project, headers: base)
        XCTAssertEqual(plan.source, .base("refs/heads/main"))
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: base, source: .fetch("origin")))
        let unavailable = try Headers.parse("# Project: Demo\n# Branch: new\n# Base: missing")
        XCTAssertThrowsError(try Context.planWorktree(project: project, headers: unavailable))
        XCTAssertEqual(try Context.prepareWorktree(plan, project: project, headers: base).branch, "new")
    }

    func testConfiguredWorktreesDirectoryIsCreatedOnlyOnRun() throws {
        try git(["branch", "fix/next"])
        try git(["branch", "named"])
        let project = try Context.register(name: "Demo", selected: primary.path)
        let folder = root.appendingPathComponent("worktrees").path
        let configured = try Context.configureProject(project, repository: primary.path, worktreesDirectory: folder)
        let headers = try Headers.parse("# Project: Demo\n# Branch: fix/next")
        let plan = try Context.planWorktree(project: configured, headers: headers)
        XCTAssertEqual(plan.target.path, configured.worktreesDirectory! + "/fix-next")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
        XCTAssertThrowsError(try Context.prepareWorktree(plan, project: configured, headers: headers, cancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
        XCTAssertEqual(try Context.prepareWorktree(plan, project: configured, headers: headers), plan.target)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder))
        let named = try Headers.parse("# Project: Demo\n# Worktree: custom name\n# Branch: named")
        XCTAssertEqual(try Context.planWorktree(project: configured, headers: named).target.path,
                       configured.worktreesDirectory! + "/custom name")
        let existing = try Headers.parse("# Project: Demo\n# Branch: feature")
        XCTAssertEqual(try Context.resolve(existing, projects: ["demo": configured], chosen: nil).path,
                       try Context.directory(linked.path))
        XCTAssertThrowsError(try Context.configureProject(project, repository: primary.path,
                                                          worktreesDirectory: primary.appendingPathComponent("nested").path))
        let store = ProjectStore(directory: root.appendingPathComponent("settings"))
        try store.save(["demo": configured])
        XCTAssertEqual(try store.load(), ["demo": configured])
    }

    func testRelocateRegistrationAfterMovingRepository() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let registry = ["demo": project]
        let headers = try Headers.parse("# Project: Demo\n# Branch: main")
        let saved = try Context.resolve(headers, projects: registry, chosen: nil)
        let moved = root.appendingPathComponent("relocated")
        try FileManager.default.moveItem(at: primary, to: moved)
        try git(["worktree", "repair", linked.path], in: moved)
        let updated = try Context.configureProject(project, repository: moved.path, worktreesDirectory: nil)
        XCTAssertEqual(updated.name, project.name)
        XCTAssertEqual(updated.root, try Context.directory(moved.path))
        XCTAssertEqual(try Context.resolve(headers, projects: ["demo": updated], chosen: nil).path, updated.root)
        XCTAssertThrowsError(try Context.resolveSavedTarget(headers, projects: ["demo": updated], target: saved))
        let feature = try Headers.parse("# Project: Demo\n# Branch: feature")
        XCTAssertEqual(try Context.resolve(feature, projects: ["demo": updated], chosen: nil).path,
                       try Context.directory(linked.path))
    }

    func testLegacyProjectDecodingAndDestination() throws {
        let project = try Context.register(name: "Demo", selected: primary.path)
        let data = try JSONSerialization.data(withJSONObject: ["name": project.name, "root": project.root,
                                                               "common": project.common!])
        let decoded = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(decoded, project)
        XCTAssertNil(decoded.worktreesDirectory)
        try git(["branch", "next"])
        let headers = try Headers.parse("# Project: Demo\n# Branch: next")
        XCTAssertEqual(try Context.planWorktree(project: decoded, headers: headers).target.path,
                       try Context.directory(root.path) + "/primary-next")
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
