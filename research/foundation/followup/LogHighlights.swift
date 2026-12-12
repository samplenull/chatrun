import Foundation

/// Extractive analysis only. Line numbers refer to sanitized log lines, not
/// raw byte offsets. The model may select IDs but never supply displayed text.
public enum LogHighlights {
    public static let minimumLines = 100
    public static let minimumBytes = 8 * 1024
    public static let maximumBytes = 512 * 1024
    public static let maximumChunks = 8

    public struct Line: Equatable {
        public let number: Int
        public let text: String
        public var numbered: String { "\(number): \(text)" }
    }

    public struct Plan {
        public let lines: [Line]
        public let required: Set<Int>
        public let chunks: [[Line]]
        public let isPartial: Bool

        public func selected(_ ids: Set<Int>) -> [Line] {
            lines.filter { required.contains($0.number) || ids.contains($0.number) }
        }

        public func verifiedIDs(_ ids: [Int], in chunk: [Line]) -> Set<Int> {
            let allowed = Set(chunk.map(\.number))
            return Set(ids.filter { allowed.contains($0) })
        }
    }

    public enum Preparation {
        case short, tooLarge, ready(Plan)
    }

    private static let diagnostic = try! NSRegularExpression(pattern:
        #"(?i)(?:\b(?:fatal error|error|warning|panic|traceback|exception)\s*:|\berror\[[^\]]+\]|\bassert(?:ion|equal|false|true)?\s+failed\b|\b(?:test case|test suite).*\bfailed\b|\b(?:failed|failure)\s*\(|\b(?:error|warning|failed|fatal)\b.*\b(?:errno|exit code)\b|^\s*(?:fatal:|npm ERR!|FAIL\b|FAILURES!))"#)
    private static let summary = try! NSRegularExpression(pattern:
        #"(?i)(?:\bexecuted\s+\d+\s+tests?\b|\btests?\s*:\s*\d+|\b\d+\s+(?:tests? passed|passed|failed|warnings?|errors?)\b|\bbuild (?:complete|succeeded|failed)\b|^\s*(?:installed|built|version|signing)\s*:|\b(?:fast-forward|already up to date)\b)"#)
    private static let noise = try! NSRegularExpression(pattern:
        #"(?i)^\s*(?:\[\s*\d+\s*[/／]\s*\d+\s*\]|\[\s*planning deferred tasks\s*\]|test case .* (?:started|passed)\b|test suite .* started\b|[-\s=]{3,})"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    public static func prepare(_ data: Data, failed: Bool) -> Preparation {
        guard data.count <= maximumBytes else { return .tooLarge }
        let plain = OutputText.plain(data)
        var parts = plain.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        guard parts.count >= minimumLines || data.count >= minimumBytes else { return .short }
        let lines = parts.enumerated().map { Line(number: $0.offset + 1, text: $0.element) }
        var required = Set<Int>()
        var candidates: [Line] = []
        for (index, line) in lines.enumerated() {
            let text = line.text
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if matches(diagnostic, text) {
                // Preserve diagnostics and surrounding source/caret context.
                for neighbor in max(0, index - 1)...min(lines.count - 1, index + 3) {
                    if !lines[neighbor].text.trimmingCharacters(in: .whitespaces).isEmpty {
                        required.insert(lines[neighbor].number)
                    }
                }
            } else if matches(summary, text) {
                required.insert(line.number)
            }
            if !matches(noise, text) { candidates.append(line) }
        }
        if failed {
            // Always include the nonempty tail of a failed run, even for
            // unknown toolchains that do not use conventional error labels.
            for line in lines.suffix(12) where !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                required.insert(line.number)
            }
        }
        if required.isEmpty {
            for line in candidates.prefix(4) + candidates.suffix(4) { required.insert(line.number) }
        }

        // Model receives only bounded candidate chunks. Required lines remain
        // visible even when no model is available or a chunk is rejected.
        var chunks: [[Line]] = []
        var chunk: [Line] = []
        var bytes = 0
        var partial = false
        for line in candidates where !required.contains(line.number) {
            let size = line.numbered.utf8.count + 1
            if size > 3000 { partial = true; continue }
            if bytes + size > 3000 || chunk.count >= 35 {
                chunks.append(chunk)
                chunk = []
                bytes = 0
            }
            if chunks.count >= maximumChunks { partial = true; break }
            chunk.append(line)
            bytes += size
        }
        if !chunk.isEmpty, chunks.count < maximumChunks { chunks.append(chunk) }
        return .ready(Plan(lines: lines, required: required, chunks: chunks, isPartial: partial))
    }

    public static func prepare(file: URL, failed: Bool) throws -> Preparation {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size <= UInt64(maximumBytes) else { return .tooLarge }
        try handle.seek(toOffset: 0)
        return prepare(try handle.read(upToCount: maximumBytes + 1) ?? Data(), failed: failed)
    }
}
