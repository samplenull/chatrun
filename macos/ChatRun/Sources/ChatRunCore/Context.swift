import Foundation

public struct ContextError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Project: Codable, Equatable {
    public let name: String
    public let root: String
    public let common: String?
    public let worktreesDirectory: String?

    public init(name: String, root: String, common: String?, worktreesDirectory: String? = nil) {
        self.name = name
        self.root = root
        self.common = common
        self.worktreesDirectory = worktreesDirectory
    }
}

public struct Target: Equatable, Codable {
    public let path: String
    public let common: String?
    public let branch: String?
}

public enum Context {
    public static func alias(_ name: String) -> String {
        name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func directory(_ path: String) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw ContextError("Choose an absolute directory.") }
        let url = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw ContextError("Directory unavailable: \(url.path)") }
        return url.path
    }

    // Do not let inherited Git overrides change repository discovery.
    public static var cleanEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("GIT_") && !["BASH_ENV", "ENV", "ZDOTDIR"].contains($0.key)
        }
    }

    // The caller must use a background queue. Read while the process runs.
    private static func command(_ executable: String, _ args: [String],
                                cwd: String? = nil, timeout: Double = 3,
                                input: FileHandle? = nil, captureError: Bool = false,
                                nonInteractiveGit: Bool = false) throws -> (Int32, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        var environment = cleanEnvironment
        if nonInteractiveGit { environment["GIT_TERMINAL_PROMPT"] = "0" }
        process.environment = environment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = input ?? FileHandle.nullDevice
        let pipe = Pipe()
        if captureError {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
        } else {
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        }
        try process.run()
        // A bounded Git/preflight call; no background shell execution.
        let timer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        if process.terminationReason == .uncaughtSignal {
            throw ContextError("Context command interrupted or timed out.")
        }
        return (process.terminationStatus, data)
    }

    private static func git(_ cwd: String, _ args: [String]) throws -> (Int32, String) {
        let (code, data) = try command("/usr/bin/git", ["-C", cwd] + args)
        guard let value = String(data: data, encoding: .utf8) else {
            throw ContextError("Git returned a non-UTF-8 path.")
        }
        return (code, value)
    }

    private static func common(_ path: String) throws -> String? {
        let (code, output) = try git(path, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        if code != 0 {
            // Fail closed for broken Git metadata rather than treat it as a plain directory.
            var cursor = URL(fileURLWithPath: path)
            while true {
                let marker = cursor.appendingPathComponent(".git").path
                if FileManager.default.fileExists(atPath: marker) {
                    throw ContextError("Cannot inspect Git repository.")
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
            // A bare repository is not an executable worktree.
            if FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("HEAD").path),
               FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("objects").path) {
                throw ContextError("Cannot inspect Git repository.")
            }
            return nil
        }
        return try directory(output.hasSuffix("\n") ? String(output.dropLast()) : output)
    }

    private static func currentBranch(_ path: String) throws -> String? {
        let (code, output) = try git(path, ["symbolic-ref", "--quiet", "--short", "HEAD"])
        if code == 1 { return nil }
        guard code == 0 else { throw ContextError("Cannot read Git branch.") }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }

    public static func worktrees(_ root: String) throws -> [Target] {
        guard let identity = try common(root) else { throw ContextError("Not a Git repository.") }
        let (code, raw) = try git(root, ["worktree", "list", "--porcelain", "-z"])
        guard code == 0 else { throw ContextError("Cannot discover Git worktrees.") }
        return raw.components(separatedBy: "\0\0").compactMap { record in
            let fields = record.components(separatedBy: "\0")
            guard let first = fields.first, first.hasPrefix("worktree "),
                  !fields.contains("bare"), !fields.contains(where: { $0 == "prunable" || $0.hasPrefix("prunable ") }),
                  let path = try? directory(String(first.dropFirst(9))) else { return nil }
            let branch = fields.first(where: { $0.hasPrefix("branch refs/heads/") })
                .map { String($0.dropFirst("branch refs/heads/".count)) }
            return Target(path: path, common: identity, branch: branch)
        }
    }

    public static func register(name: String, selected: String) throws -> Project {
        let path = try directory(selected)
        let identity = try common(path)
        if identity != nil {
            let trees = try worktrees(path)
            guard let primary = trees.first, trees.contains(where: { $0.path == path }) else {
                throw ContextError("Choose the root of a Git worktree, not a subdirectory.")
            }
            // Git lists the main worktree first; do not silently promote a linked worktree.
            let (code, raw) = try git(path, ["worktree", "list", "--porcelain", "-z"])
            guard code == 0, let first = raw.components(separatedBy: "\0").first,
                  first.hasPrefix("worktree "), try directory(String(first.dropFirst(9))) == primary.path else {
                throw ContextError("Primary checkout is unavailable.")
            }
            return Project(name: name, root: primary.path, common: identity)
        }
        return Project(name: name, root: path, common: nil)
    }

    /// Explicit registry edit only. Re-register the primary checkout at its new
    /// location; never move files, repair Git metadata, or rewrite saved runs here.
    public static func configureProject(_ project: Project, repository: String,
                                        worktreesDirectory: String?) throws -> Project {
        let registered = try register(name: project.name, selected: repository)
        let selected = worktreesDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selected, !selected.isEmpty else { return registered }
        guard registered.common != nil else {
            throw ContextError("Worktrees directory requires a Git repository.")
        }
        let folder = try plannedDirectory(selected)
        let parent = URL(fileURLWithPath: folder).deletingLastPathComponent().path
        let inspected = FileManager.default.fileExists(atPath: folder) ? folder : parent
        guard try common(inspected) == nil else {
            throw ContextError("Choose a worktrees directory outside any Git checkout.")
        }
        return Project(name: registered.name, root: registered.root, common: registered.common,
                       worktreesDirectory: folder)
    }

    // A single missing directory is permitted only when its parent already exists.
    // Canonicalize the parent and reject dangling symlinks instead of following them.
    private static func plannedDirectory(_ value: String) throws -> String {
        let expanded = (value as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw ContextError("Choose an absolute directory.") }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return try directory(url.path) }
        guard (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil else {
            throw ContextError("Directory is an unavailable symbolic link.")
        }
        let parent = try directory(url.deletingLastPathComponent().path)
        return URL(fileURLWithPath: parent).appendingPathComponent(url.lastPathComponent).path
    }

    private static func worktreeParent(_ value: String, project: Project) throws -> String {
        if value == project.worktreesDirectory {
            let path = try plannedDirectory(value)
            guard path == value else { throw ContextError("Configured worktrees directory changed. Review project settings.") }
            let inspected = FileManager.default.fileExists(atPath: path)
                ? path : URL(fileURLWithPath: path).deletingLastPathComponent().path
            guard try common(inspected) == nil else {
                throw ContextError("Configured worktrees directory is inside a Git checkout.")
            }
            return path
        }
        return try directory(value)
    }

    public static func defaultWorktreeDestination(project: Project, headers: Headers) -> String {
        let root = URL(fileURLWithPath: project.root)
        let parent = project.worktreesDirectory.map { URL(fileURLWithPath: $0) }
            ?? root.deletingLastPathComponent()
        if let wanted = headers.worktree {
            if wanted.hasPrefix("/") || wanted.hasPrefix("~/") {
                return (wanted as NSString).expandingTildeInPath
            }
            return parent.appendingPathComponent(wanted).path
        }
        let branch = (headers.branch ?? "").replacingOccurrences(of: "/", with: "-")
        let name = project.worktreesDirectory == nil ? root.lastPathComponent + "-" + branch : branch
        return parent.appendingPathComponent(name).path
    }

    public static func inspect(_ path: String) throws -> Target {
        let path = try directory(path)
        let identity = try common(path)
        return Target(path: path, common: identity, branch: identity == nil ? nil : try currentBranch(path))
    }

    public static func resolve(_ headers: Headers, projects: [String: Project], chosen: String?) throws -> Target {
        guard let name = headers.project else {
            // An explicit CWD is authoritative; a folder choice only overrides the home default.
            return try inspect(headers.cwd ?? chosen ?? FileManager.default.homeDirectoryForCurrentUser.path)
        }
        guard let entry = projects[alias(name)] else {
            throw ContextError("Unregistered project: \(name). Choose its directory.")
        }
        let root = try directory(entry.root)
        guard root == entry.root, try common(root) == entry.common else {
            throw ContextError("Registered repository identity changed: \(name).")
        }
        if entry.common == nil {
            guard headers.worktree == nil && headers.branch == nil else {
                throw ContextError("Project is not a Git repository: \(name).")
            }
            return try inspect(root)
        }
        var candidates = try worktrees(root)
        if let wanted = headers.worktree {
            if wanted.hasPrefix("/") || wanted.hasPrefix("~/") {
                let path = try directory(wanted)
                candidates = candidates.filter { $0.path == path }
            } else {
                candidates = candidates.filter { URL(fileURLWithPath: $0.path).lastPathComponent == wanted }
            }
        }
        if let branch = headers.branch { candidates = candidates.filter { $0.branch == branch } }
        if headers.worktree == nil && headers.branch == nil { candidates = candidates.filter { $0.path == root } }
        if candidates.count > 1, let chosen { candidates = candidates.filter { $0.path == chosen } }
        guard candidates.count == 1, let target = candidates.first else {
            throw ContextError(candidates.isEmpty ? "No matching worktree for \(name)." : "Ambiguous worktree for \(name).")
        }
        try revalidate(target)
        return target
    }

    // A concrete result avoids generic throwing Result initializers inside
    // nested dispatch closures (Swift 6.4 IRGen crash in an optimized build).
    public enum Preview {
        case resolved(Target, WorktreePlan?)
        case failed(String)
    }

    public static func preview(_ headers: Headers, projects: [String: Project],
                               chosen: String?, savedTarget: Target?) -> Preview {
        do {
            if let savedTarget {
                return .resolved(try resolveSavedTarget(headers, projects: projects, target: savedTarget), nil)
            }
            do {
                return .resolved(try resolve(headers, projects: projects, chosen: chosen), nil)
            } catch {
                guard let name = headers.project, let entry = projects[alias(name)],
                      headers.branch != nil else { throw error }
                let plan = try planWorktree(project: entry, headers: headers)
                return .resolved(plan.target, plan)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func syntaxError(_ script: String) -> String? {
        syntaxDiagnostic(script)?.message
    }

    public static func syntaxDiagnostic(_ script: String) -> ShellSyntaxDiagnostic? {
        do {
            try validateScript(script)
            return nil
        } catch let diagnostic as ShellSyntaxDiagnostic {
            return diagnostic
        } catch {
            return ShellSyntaxDiagnostic(message: error.localizedDescription, line: nil)
        }
    }

    /// Replay must never select another directory or branch or prepare a new worktree.
    public static func resolveSavedTarget(_ headers: Headers, projects: [String: Project], target: Target) throws -> Target {
        let resolved = try resolve(headers, projects: projects, chosen: target.path)
        guard resolved == target else {
            throw ContextError("Saved execution context changed. Edit the context before running.")
        }
        return resolved
    }

    public static func revalidate(_ target: Target) throws {
        guard try inspect(target.path) == target else {
            throw ContextError("Directory, repository identity or branch changed. Resolve context again.")
        }
    }


    public struct WorktreePlan: Equatable {
        public enum Source: Equatable {
            case local, tracking(String), fetch(String), base(String)
        }
        public let target: Target
        public let source: Source

        public var summary: String {
            switch source {
            case .local: return "Create worktree from local branch"
            case .tracking(let remote): return "Create worktree from \(remote)/\(target.branch ?? "")"
            case .fetch(let remote): return "Fetch \(remote)/\(target.branch ?? "") and create worktree"
            case .base(let ref): return "Create new branch from \(ref) and worktree"
            }
        }
    }

    public static func configuredRemotes(project: Project) throws -> [String] {
        let (code, names) = try git(project.root, ["remote"])
        guard code == 0 else { throw ContextError("Cannot list Git remotes.") }
        return names.split(separator: "\n").map(String.init).sorted()
    }

    private static func preferredRemote(project: Project, remotes: [String]) throws -> String? {
        let (code, raw) = try git(project.root, ["config", "--local", "--get", "checkout.defaultRemote"])
        if code == 0 {
            let name = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
            guard remotes.contains(name) else {
                throw ContextError("Configured checkout.defaultRemote is unavailable: \(name). Choose a remote.")
            }
            return name
        }
        guard code == 1 else { throw ContextError("Cannot read checkout.defaultRemote.") }
        return remotes.contains("origin") ? "origin" : nil
    }

    private static func explicitBase(_ name: String, options: BranchOptions) throws -> String {
        let matches = options.bases.filter { ref in
            ref == name || ref == "refs/heads/" + name || ref == "refs/remotes/" + name
        }
        guard matches.count == 1, let ref = matches.first else {
            throw ContextError("Base must identify exactly one existing local or remote-tracking branch: \(name).")
        }
        return ref
    }

    // Preview only: inspect refs and paths, never fetch, checkout, or create a directory.
    public static func planWorktree(project: Project, headers: Headers,
                                    destination: String? = nil,
                                    source: WorktreePlan.Source? = nil) throws -> WorktreePlan {
        guard let branch = headers.branch, let identity = project.common,
              headers.project.map(alias) == alias(project.name),
              try directory(project.root) == project.root, try common(project.root) == identity else {
            throw ContextError("A registered Git project and explicit Branch are required.")
        }
        let options = try branchOptions(project: project, branch: branch)
        let trees = try worktrees(project.root)
        guard !trees.contains(where: { $0.branch == branch }) else {
            throw ContextError("Branch already has a worktree. Resolve or edit the Worktree header.")
        }
        if let wanted = headers.worktree, !wanted.hasPrefix("/"), !wanted.hasPrefix("~/") {
            guard !wanted.contains("/"), wanted != ".", wanted != ".." else {
                throw ContextError("Worktree must be a directory name or absolute path.")
            }
            guard !trees.contains(where: { URL(fileURLWithPath: $0.path).lastPathComponent == wanted }) else {
                throw ContextError("A worktree with this name exists on another branch.")
            }
        }
        let requested = defaultWorktreeDestination(project: project, headers: headers)
        let expanded = ((destination ?? requested) as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw ContextError("Choose an absolute worktree path.") }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let parent = try worktreeParent(url.deletingLastPathComponent().path, project: project)
        let path = URL(fileURLWithPath: parent).appendingPathComponent(url.lastPathComponent).path
        guard !FileManager.default.fileExists(atPath: path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil else {
            throw ContextError("Worktree destination already exists.")
        }
        if let wanted = headers.worktree {
            if wanted.hasPrefix("/") || wanted.hasPrefix("~/") {
                let wantedURL = URL(fileURLWithPath: requested).standardizedFileURL
                let wantedParent = try worktreeParent(wantedURL.deletingLastPathComponent().path, project: project)
                guard URL(fileURLWithPath: wantedParent).appendingPathComponent(wantedURL.lastPathComponent).path == path else {
                    throw ContextError("Destination does not match the Worktree header.")
                }
            } else if url.lastPathComponent != wanted {
                throw ContextError("Destination does not match the Worktree header.")
            }
        }

        let remotes = try configuredRemotes(project: project)
        func remoteSource(_ name: String) -> WorktreePlan.Source {
            options.remotes.contains(name) ? .tracking(name) : .fetch(name)
        }
        let selected: WorktreePlan.Source
        if options.localExists {
            selected = source ?? .local
        } else if let name = headers.remote {
            guard remotes.contains(name), !name.hasPrefix("-") else {
                throw ContextError("Requested remote is unavailable: \(name).")
            }
            // Revalidate an approved fetch even if its tracking ref appeared since preview.
            if let source {
                guard source == .fetch(name) || source == .tracking(name) else {
                    throw ContextError("Plan does not match the Remote header.")
                }
                selected = source
            } else { selected = remoteSource(name) }
        } else if let name = headers.base {
            let ref = try explicitBase(name, options: options)
            guard source == nil || source == .base(ref) else {
                throw ContextError("Plan does not match the Base header.")
            }
            selected = .base(ref)
        } else if let source { selected = source }
        else if let remote = try preferredRemote(project: project, remotes: remotes) {
            selected = remoteSource(remote)
        } else if options.remotes.count == 1 { selected = .tracking(options.remotes[0]) }
        else if remotes.count == 1 { selected = remoteSource(remotes[0]) }
        else { throw ContextError("Choose a remote or an explicit base branch to prepare this worktree.") }
        switch selected {
        case .local:
            guard options.localExists else { throw ContextError("Local branch is unavailable.") }
        case .tracking(let remote):
            guard !options.localExists, options.remotes.contains(remote) else { throw ContextError("Tracking branch plan changed.") }
        case .fetch(let remote):
            guard !options.localExists, remotes.contains(remote), !remote.hasPrefix("-") else {
                throw ContextError("Remote branch plan changed.")
            }
        case .base(let ref):
            guard !options.localExists, options.remotes.isEmpty, options.bases.contains(ref) else {
                throw ContextError("Base branch plan changed.")
            }
        }
        return WorktreePlan(target: Target(path: path, common: identity, branch: branch), source: selected)
    }

    // Only after Run: recheck the exact approved plan, then perform bounded Git operations.
    // Cancellation is checked between operations; never delete a partially prepared worktree.
    public static func prepareWorktree(_ plan: WorktreePlan, project: Project, headers: Headers,
                                       cancelled: () -> Bool = { false },
                                       log: (String) throws -> Void = { _ in }) throws -> Target {
        func checkCancellation() throws {
            if cancelled() { throw ContextError("Run cancelled during workspace preparation.") }
        }
        try checkCancellation()
        let current = try planWorktree(project: project, headers: headers,
                                       destination: plan.target.path, source: plan.source)
        guard current == plan, let branch = plan.target.branch else {
            throw ContextError("Workspace preparation plan changed. Review the context again.")
        }
        try log("Preparing workspace: \(plan.target.path)")
        var remote: String?
        var base: String?
        switch plan.source {
        case .local: break
        case .tracking(let name): remote = name
        case .base(let ref): base = ref
        case .fetch(let name):
            try checkCancellation()
            try log("Fetching branch: \(name)/\(branch)")
            let refspec = "refs/heads/\(branch):refs/remotes/\(name)/\(branch)"
            let (code, diagnostics) = try command("/usr/bin/git",
                ["-C", project.root, "fetch", "--no-tags", "--no-recurse-submodules", "--", name, refspec],
                timeout: 120, captureError: true, nonInteractiveGit: true)
            guard code == 0 else {
                let detail = String(decoding: diagnostics, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw ContextError("Git fetch failed. No new branch was guessed. " + String(detail.prefix(1000)))
            }
            remote = name
        }
        try checkCancellation()
        let parent = URL(fileURLWithPath: plan.target.path).deletingLastPathComponent().path
        if parent == project.worktreesDirectory {
            _ = try worktreeParent(parent, project: project)
            if !FileManager.default.fileExists(atPath: parent) {
                try log("Creating worktrees directory: \(parent)")
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: false)
            }
            _ = try worktreeParent(parent, project: project)
        }
        try checkCancellation()
        try log("Creating worktree: \(branch)")
        let target = try createWorktree(project: project, headers: headers, destination: plan.target.path,
                                        remote: remote, baseRef: base)
        guard target == plan.target else { throw ContextError("Prepared workspace does not match the approved plan.") }
        try log("Workspace ready: \(target.path)")
        try checkCancellation()
        return target
    }

    // This changes Git state only after an explicit Run or direct core API call.
    public static func createWorktree(project: Project, headers: Headers, destination: String,
                                      remote: String? = nil, baseRef: String? = nil) throws -> Target {
        guard let branch = headers.branch, let identity = project.common,
              try directory(project.root) == project.root, try common(project.root) == identity else {
            throw ContextError("A registered Git project and explicit Branch are required.")
        }
        let (valid, _) = try git(project.root, ["check-ref-format", "--branch", branch])
        guard valid == 0, !branch.hasPrefix("-"), !branch.hasPrefix("@") else {
            throw ContextError("Invalid literal branch name.")
        }
        let expanded = (destination as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let parent = try directory(url.deletingLastPathComponent().path)
        let path = URL(fileURLWithPath: parent).appendingPathComponent(url.lastPathComponent).path
        guard !FileManager.default.fileExists(atPath: path),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil else {
            throw ContextError("Worktree destination already exists.")
        }
        if let wanted = headers.worktree {
            let matches: Bool
            if wanted.hasPrefix("/") || wanted.hasPrefix("~/") {
                let requested = URL(fileURLWithPath: (wanted as NSString).expandingTildeInPath).standardizedFileURL
                let requestedParent = try directory(requested.deletingLastPathComponent().path)
                matches = URL(fileURLWithPath: requestedParent).appendingPathComponent(requested.lastPathComponent).path == path
            } else { matches = wanted == url.lastPathComponent }
            guard matches else { throw ContextError("Destination does not match the Worktree header.") }
        }
        let trees = try worktrees(project.root)
        guard !trees.contains(where: { $0.branch == branch }) else {
            throw ContextError("Branch is already checked out. Resolve or edit the Worktree header.")
        }
        let (local, _) = try git(project.root, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch])
        var args = ["-C", project.root, "worktree", "add"]
        if let remote {
            guard baseRef == nil, local != 0, !remote.isEmpty, !remote.hasPrefix("-") else {
                throw ContextError("Tracking branch plan no longer matches Git state.")
            }
            let ref = "refs/remotes/" + remote + "/" + branch
            let (exists, _) = try git(project.root, ["show-ref", "--verify", "--quiet", ref])
            guard exists == 0 else { throw ContextError("Remote-tracking branch is unavailable. Fetch explicitly first.") }
            args += ["--track", "-b", branch, "--", path, ref]
        } else if let baseRef {
            guard local != 0, (baseRef.hasPrefix("refs/heads/") || baseRef.hasPrefix("refs/remotes/")),
                  try branchOptions(project: project, branch: branch).bases.contains(baseRef) else {
                throw ContextError("Base branch is unavailable or the creation plan changed.")
            }
            args += ["--no-track", "-b", branch, "--", path, baseRef]
        } else {
            guard local == 0 else { throw ContextError("Local branch does not exist. Choose a fetched remote or an explicit base branch.") }
            args += ["--", path, branch]
        }
        let (code, diagnostics) = try command("/usr/bin/git", args, timeout: 120,
                                              captureError: true, nonInteractiveGit: true)
        guard code == 0 else {
            let detail = String(decoding: diagnostics, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ContextError("Git worktree add failed. Inspect Git state before retrying. " + String(detail.prefix(1000)))
        }
        let target = try resolve(headers, projects: [alias(project.name): project], chosen: path)
        guard target.path == path else { throw ContextError("Created worktree does not match requested context.") }
        return target
    }

    public static func availableTrackingRemotes(project: Project, branch: String) throws -> [String] {
        let (local, _) = try git(project.root, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch])
        if local == 0 { return [] }
        let (code, names) = try git(project.root, ["remote"])
        guard code == 0 else { throw ContextError("Cannot list Git remotes.") }
        return try names.split(separator: "\n").map(String.init).filter { remote in
            let (exists, _) = try git(project.root, ["show-ref", "--verify", "--quiet", "refs/remotes/" + remote + "/" + branch])
            return exists == 0
        }
    }

    public struct BranchOptions {
        public let localExists: Bool
        public let remotes: [String]
        public let bases: [String]
    }

    public static func branchOptions(project: Project, branch: String) throws -> BranchOptions {
        guard let identity = project.common, try directory(project.root) == project.root,
              try common(project.root) == identity else {
            throw ContextError("Registered Git repository changed.")
        }
        guard !branch.hasPrefix("-"), !branch.hasPrefix("@"),
              try git(project.root, ["check-ref-format", "--branch", branch]).0 == 0 else {
            throw ContextError("Invalid literal branch name.")
        }
        let local = try git(project.root, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch]).0 == 0
        if local { return BranchOptions(localExists: true, remotes: [], bases: []) }
        let remotes = try availableTrackingRemotes(project: project, branch: branch)
        let (code, raw) = try git(project.root, ["for-each-ref", "--format=%(refname)%09%(symref)", "refs/heads/", "refs/remotes/"])
        guard code == 0 else { throw ContextError("Cannot discover base branches.") }
        let bases = raw.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 2, fields[1].isEmpty else { return nil }
            return String(fields[0])
        }
        return BranchOptions(localExists: false, remotes: remotes.sorted(), bases: bases.sorted())
    }

    public static func validateScript(_ script: String) throws {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ContextError("Input is empty.")
        }
        guard script.utf8.count <= 60 * 1024, !script.contains("\0") else {
            throw ContextError("Input exceeds 60 KiB or contains a NUL byte.")
        }
        // Check a named private file so zsh reports source line numbers.
        // Only the temporary path, never the script contents, is a process argument.
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("chatrun-preflight-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let file = temp.appendingPathComponent("input")
        guard fm.createFile(atPath: file.path, contents: Data(script.utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            throw ContextError("Cannot prepare shell syntax check.")
        }
        let (code, diagnostics) = try command("/bin/zsh", ["-f", "-n", file.path], captureError: true)
        if code != 0 {
            let output = String(decoding: diagnostics, as: UTF8.self)
            // Keep the diagnostic stable and omit the random temporary path.
            let prefix = file.path + ":"
            let normalized = output.hasPrefix(prefix) ? "zsh:" + String(output.dropFirst(prefix.count)) : output
            throw ShellSyntaxDiagnostic.fromZsh(normalized)
        }
    }

    public static func formatWarning(_ script: String) -> String? {
        let text = script.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("[cwd] "), text.contains("\n[script]\n"), text.contains("\n[output]\n") {
            return "This looks like a ChatRun report."
        }
        if text.hasPrefix("\u{60}\u{60}\u{60}") || text.hasPrefix("~~~") { return "This looks like fenced Markdown." }
        if text.range(of: #"(?i)^<(?:!doctype\s+html|html\b|\?xml\b|body\b|head\b)"#, options: .regularExpression) != nil {
            return "This looks like HTML or XML."
        }
        if text.hasPrefix("{") || text.hasPrefix("["),
           let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
           object is [String: Any] || object is [Any] { return "This looks like JSON." }
        if text.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil { return "This looks like a URL." }
        return nil
    }
}


public struct ProjectStore {
    private let directory: URL
    public init(directory: URL) { self.directory = directory }
    private var file: URL { directory.appendingPathComponent("projects.json") }

    public func load() throws -> [String: Project] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Project].self, from: Data(contentsOf: file))
    }

    public func save(_ projects: [String: Project]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONEncoder().encode(projects)
        try data.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
