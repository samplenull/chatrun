import Foundation

/// Presentation-only UTF-16 ranges over the sanitized log. Never changes run status.
public enum OutputHighlight {
    public enum Role: Hashable {
        case error, errorMessage, warning, success, progress, detail, reference, addition, deletion, modified
    }
    public struct Span: Equatable {
        public let range: NSRange
        public let role: Role
    }
    public struct Result {
        public var spans: [Span] = []
        public var diagnostics: [Span] = []
    }

    private struct Rule {
        let regex: NSRegularExpression
        let role: Role
        let group: Int
        init(_ pattern: String, _ role: Role, _ group: Int = 0) {
            regex = try! NSRegularExpression(pattern: pattern)
            self.role = role
            self.group = group
        }
    }

    // Match specific tool output, not every occurrence of words like "error".
    private static let diagnostics = [
        Rule(#"(?i)(?:^|\s)(fatal error:|fatal:|error(?:\[[^\]\r\n]+\])?:|panic:|Traceback \(most recent call last\):|[\w.]+(?:Error|Exception):|\[runner error\]|CONFLICT \([^)]+\):|npm ERR!|Target app did not quit; installation refused\.|(?-i:FAIL(?:URES)?)(?=[:!\s]|$)|\b(?:build|test (?:case|suite|run))\b.{0,160}?\bfailed\b|\b[1-9]\d* (?:failures?|errors?)\b|(?:✘|✗) Test\b.*(?:failed|recorded an issue)|(?:iOS )?deployment stopped \(exit [1-9]\d*\)|\*\* [A-Z ]+FAILED \*\*)"#, .error, 1),
        Rule(#"(?i)(?:^|\s)(warning:|warn:|[\w.]+Warning:|npm WARN|\b[1-9]\d* warnings?\b)"#, .warning, 1)
    ]
    // Shared semantic anchors: Compact retains evidence, while the editor colors it.
    private static let milestones = [
        Rule(#"(?i)^\s*(\*\* [A-Z ]+SUCCEEDED \*\*|App installed:|Workspace ready:|[✔✓] Test run\b.*\bpassed\b|All (?:checks|tests) (?:complete|passed)\b|Executed \d+ tests?, with 0 failures\b|(?:Tests?:\s*)?\d+ passed\b|OK$)"#, .success, 1),
        Rule(#"(?i)^\s*((?:Application|Widget): expires\b|Ran \d+ tests?\b|(?:Version|Signing|Git):|Test session results\b|Tests?:)"#, .detail, 1),
        Rule(#"(?i)^\s*((?:Installing|Launching|Downloading|Uploading)\b.*|(?:Preparing workspace|Fetching branch|Creating worktree):)"#, .progress, 1)
    ]

    // Extra diagnostic anchors used by both views; avoid bare words in filenames.
    private static let additionalDiagnostics = [
        Rule(#"(?i)^\s*(Undefined symbols\b|ld:|Problem \d+|Dependencies could not be resolved|Your requirements could not be resolved|Process terminated|The following build commands|There (?:was|were) [1-9]\d* failures?|SQLSTATE\b)"#, .error, 1),
        Rule(#"(?i)(?:^|\s)((?:fatal|panic|exception|timeout|aborted|denied|failed|crashed)(?:[.!:]|$))"#, .error, 1)
    ]

    private static let diagnosticRules = diagnostics + additionalDiagnostics
    private static let presentationRules = milestones + rules

    static func diagnosticRole(_ text: String) -> Role? {
        let range = NSRange(location: 0, length: text.utf16.count)
        return diagnosticRules.first {
            $0.regex.firstMatch(in: text, range: range) != nil
        }?.role
    }

    static func milestoneRole(_ text: String) -> Role? {
        let range = NSRange(location: 0, length: text.utf16.count)
        return milestones.first { $0.regex.firstMatch(in: text, range: range) != nil }?.role
    }

    private static let rules = [
        Rule(#"(?i)^\s*(Build (?:complete!|succeeded)|Installed:|Built:|Fast-forward\b|Already up[ -]to[ -]date\b|Everything up-to-date\b|Test (?:Case|Suite|run)\b.{0,160}?\bpassed\b|All (?:checks|tests) (?:complete|passed)\b)"#, .success, 1),
        Rule(#"(?i)\b(?:\d+ (?:tests? passed|passed|insertions?\(\+\))|0 (?:failures|errors))\b|\bOK$"#, .success),
        Rule(#"(?i)^\s*(?:Building for .+|Compiling .+|Linking .+|\[(?:Constructing description|Planning deferred tasks)\])$"#, .progress),
        Rule(#"^\s*(\[\s*\d+\s*/\s*\d+\s*\])"#, .progress, 1),
        Rule(#"(?i)^\s*(?:Using configured .+|Replacing existing signature|Launch it with:.*|From\s+\S+|To\s+\S+|(?:remote: )?(?:Enumerating|Counting|Compressing|Receiving|Resolving|Writing) objects:.*)$"#, .detail),
        Rule(#"^\s*((?:SwiftCompile|SwiftEmitModule|SwiftDriver(?:JobDiscovery)?|SwiftMergeGeneratedHeaders|SwiftExplicitDependencyGeneratePcm|CompileC|CompileSwift|Ld|CodeSign|Copy(?:SwiftLibs)?|ProcessInfoPlistFile|ExtractAppIntentsMetadata|AppIntentsSSUTraining|Validate(?:EmbeddedBinary)?|Touch|PruneExplicitPrecompiledModules|RegisterExecutionPolicyException|ConstructStubExecutorLinkFileList)\b)"#, .progress, 1),
        Rule(#"(?:^|\s)((?:/|~/|file:///)[^\s]+)"#, .detail, 1),
        Rule(#"^\s*(?:[<>]\s+|commit\s+)?([0-9a-f]{7,40})(?=\s|$|\.\.)"#, .detail, 1),
        Rule(#"^\s*([<>])\s+[0-9a-f]{7,40}\b"#, .reference, 1),
        Rule(#"^\s*(?:\*?\s*[<>]?\s*[0-9a-f]{7,40}\s+)(\((?:HEAD|origin/|tag:|refs/)[^)]*\))"#, .reference, 1),
        Rule(#"(?<=\.\.)[0-9a-f]{7,40}\b"#, .detail),
        Rule(#"^\s*(?:[0-9a-f]{7,40}\.\.[0-9a-f]{7,40}\s+|\*\s+\[(?:new branch|new tag|deleted)\]\s+|\+\s+[0-9a-f.]+\s+)(\S+\s+->\s+\S+)"#, .reference, 1),
        Rule(#"^\s*(?:##\s+|On branch\s+|HEAD is now at\s+|Switched to (?:a new )?branch\s+|Deleted branch\s+)([^\r\n]+?)(?=\s+\[|\s+\(was|\s*$)"#, .reference, 1),
        Rule(#"\[(?:ahead|behind)\s+\d+(?:,\s*(?:ahead|behind)\s+\d+)?\]"#, .modified),
        Rule(#"\[(?:new branch|new tag)\]"#, .addition),
        Rule(#"\[deleted\]"#, .deletion),
        Rule(#"\b\d+ insertions?\(\+\)"#, .addition),
        Rule(#"\b\d+ deletions?\(-\)"#, .deletion),
        Rule(#"^\s*[^|\r\n]+\|\s+\d+\s+(\++)"#, .addition, 1),
        Rule(#"^\s*[^|\r\n]+\|\s+\d+\s+\+*(-+)"#, .deletion, 1),
        Rule(#"^\s*(?:•\s+)?([A-Za-z][A-Za-z0-9_ ]{0,48})(?=\s*[:=]\s)"#, .reference, 1)
    ]
    private static let compactLabel = try! NSRegularExpression(pattern: #"^\d+(?:–\d+ ×\d+)?: "#)
    private static let status = try! NSRegularExpression(pattern: #"^([ MADRCU?!]{2}) (.+)$"#)
    private static let longStatus = [
        Rule(#"^\s*(modified:|renamed:|copied:)"#, .modified, 1),
        Rule(#"^\s*(new file:)"#, .addition, 1),
        Rule(#"^\s*(deleted:)"#, .deletion, 1),
        Rule(#"^\s*(both modified:|both added:|both deleted:)"#, .error, 1)
    ]

    public static func classify(_ text: String, compact: Bool = false) -> Result {
        let source = text as NSString
        var result = Result()
        var offset = 0
        var inStatus = false
        var inDiff = false
        while offset < source.length {
            let line = source.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(line)
            // Do not run regex over exceptionally long, often machine-generated rows.
            guard line.length <= 4096 else { continue }
            var content = source.substring(with: line)
            while content.hasSuffix("\n") || content.hasSuffix("\r") { content.removeLast() }
            var start = line.location
            if compact {
                let length = content.utf16.count
                guard let prefix = compactLabel.firstMatch(in: content, range: NSRange(location: 0, length: length)) else { continue }
                start += prefix.range.length
                content = (content as NSString).substring(from: prefix.range.length)
            }
            let length = content.utf16.count
            guard length > 0 else { continue }
            let full = NSRange(location: 0, length: length)
            var claimed: [NSRange] = []
            func add(_ range: NSRange, _ role: Role) {
                guard range.location != NSNotFound, range.length > 0,
                      !claimed.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return }
                claimed.append(range)
                result.spans.append(Span(range: NSRange(location: start + range.location, length: range.length), role: role))
            }
            func apply(_ rule: Rule) {
                for match in rule.regex.matches(in: content, range: full) { add(match.range(at: rule.group), rule.role) }
            }

            if content.hasPrefix("diff --git ") { inDiff = true; inStatus = false }
            if content.hasPrefix("## ") || content.hasPrefix("On branch ") { inStatus = true; inDiff = false }
            // Diff body is data, not diagnostic messages.
            if inDiff {
                if content.hasPrefix("@@") || content.hasPrefix("diff --git ") || content.hasPrefix("index ") {
                    add(full, .detail); continue
                }
                if content.hasPrefix("+") { add(full, .addition); continue }
                if content.hasPrefix("-") { add(full, .deletion); continue }
                if content.hasPrefix(" ") || content.hasPrefix("\\ No newline") { continue }
                inDiff = false
            }

            for rule in diagnosticRules {
                if let match = rule.regex.firstMatch(in: content, range: full) {
                    let marker = match.range(at: rule.group)
                    add(marker, rule.role)
                    if rule.role == .error, NSMaxRange(marker) < length {
                        add(NSRange(location: NSMaxRange(marker), length: length - NSMaxRange(marker)), .errorMessage)
                    }
                    let first = (content as NSString).rangeOfComposedCharacterSequence(at: 0)
                    result.diagnostics.append(Span(range: NSRange(location: start, length: first.length), role: rule.role))
                    break
                }
            }
            if inStatus {
                if let match = status.firstMatch(in: content, range: full) {
                    let code = (content as NSString).substring(with: match.range(at: 1))
                    let conflict = ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(code)
                    if conflict {
                        add(match.range(at: 1), .error)
                        if !result.diagnostics.contains(where: { $0.range.location == start }) {
                            result.diagnostics.append(Span(range: NSRange(location: start, length: 1), role: .error))
                        }
                    } else {
                        let role: Role = code.contains("D") ? .deletion : code.contains("A") ? .addition : code.contains("M") || code.contains("R") ? .modified : .detail
                        add(match.range(at: 1), role)
                    }
                    continue
                }
                for rule in longStatus { apply(rule) }
            }
            for rule in presentationRules { apply(rule) }
        }
        return result
    }
}
