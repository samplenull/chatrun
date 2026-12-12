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
                                cwd: String? = nil) throws -> (Int32, Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = cleanEnvironment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // A bounded Git/preflight call; no background shell execution.
        let timer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timer)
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

    public static func inspect(_ path: String) throws -> Target {
        let path = try directory(path)
        let identity = try common(path)
        return Target(path: path, common: identity, branch: identity == nil ? nil : try currentBranch(path))
    }

    public static func resolve(_ headers: Headers, projects: [String: Project], chosen: String?) throws -> Target {
        guard let name = headers.project else {
            guard let chosen else { throw ContextError("No Project header. Choose a directory for this input.") }
            return try inspect(chosen)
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

    public static func revalidate(_ target: Target) throws {
        guard try inspect(target.path) == target else {
            throw ContextError("Directory, repository identity or branch changed. Resolve context again.")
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
