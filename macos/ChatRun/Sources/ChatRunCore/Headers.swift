import Foundation

public struct Headers: Equatable {
    public let project: String?
    public let worktree: String?
    public let branch: String?
    public let cwd: String?

    public enum Invalid: LocalizedError {
        case empty(String), duplicate(String), missingProject, conflictingContext
        public var errorDescription: String? {
            switch self {
            case .empty(let key): return "Empty \(key) header."
            case .duplicate(let key): return "Duplicate \(key) header."
            case .missingProject: return "Worktree and Branch require Project."
            case .conflictingContext: return "Project and CWD cannot be combined."
            }
        }
    }

    public static func parse(_ script: String) throws -> Headers {
        var values: [String: String] = [:]
        for line in script.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard trimmed.hasPrefix("#") else { break }
            // A shebang and ordinary comments are not metadata.
            let comment = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            guard let colon = comment.firstIndex(of: ":") else { continue }
            let rawKey = comment[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard let key = ["Project", "Worktree", "Branch", "CWD"].first(where: { $0.lowercased() == rawKey }) else { continue }
            let value = comment[comment.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { throw Invalid.empty(key) }
            guard values[key] == nil else { throw Invalid.duplicate(key) }
            values[key] = value
        }
        if values["Project"] != nil && values["CWD"] != nil { throw Invalid.conflictingContext }
        if values["Project"] == nil && (values["Worktree"] != nil || values["Branch"] != nil) {
            throw Invalid.missingProject
        }
        return Headers(project: values["Project"], worktree: values["Worktree"], branch: values["Branch"], cwd: values["CWD"])
    }
}
