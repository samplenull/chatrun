import Foundation

/// The same immutable, sanitized excerpt is shown in Compact and put into the report.
public struct CompactOutput: Sendable {
    public let runID: UUID
    public let text: String
    public let totalLines: Int
    public let shownLines: Int
    public let originalBytes: Int

    /// Keep live output untouched. The UI uses this policy only for saved runs.
    /// CRLF counts once, while standalone CR progress updates count as rows.
    public static func availability(preview: Data, truncated: Bool) -> (offered: Bool, automatic: Bool) {
        if truncated || preview.count >= 16 * 1024 { return (true, true) }
        var breaks = 0
        var previousCR = false
        for byte in preview {
            if byte == 13 || (byte == 10 && !previousCR) {
                breaks += 1
                if breaks >= 120 { return (true, true) }
            }
            previousCR = byte == 13
        }
        return (preview.count >= 4096 || breaks >= 40, false)
    }

    /// Decide whether a completed scan actually improves on the full Output.
    /// A truncated preview always keeps Compact available for access to earlier evidence.
    public func presentation(truncated: Bool) -> (offered: Bool, automatic: Bool) {
        if truncated { return (true, true) }
        let removed = totalLines - shownLines
        let saved = originalBytes - text.utf8.count
        let lineRatio = Double(removed) / Double(max(1, totalLines))
        let byteRatio = Double(saved) / Double(max(1, originalBytes))
        let offered = (removed >= 5 && lineRatio >= 0.10 && saved > 0)
            || (saved >= 1024 && byteRatio >= 0.10)
        let automatic = offered && ((removed >= 10 && lineRatio >= 0.40)
            || (saved >= 4096 && byteRatio >= 0.40))
        return (offered, automatic)
    }

    public init(file: URL, runID: UUID) throws {
        self.runID = runID
        let file = try FileHandle(forReadingFrom: file)
        defer { try? file.close() }
        var scanner = OutputText.Scanner()
        var builder = Builder()
        var line = [UInt8]()
        var clipped = false
        var byteCount = 0
        while true {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: 64 * 1024), !data.isEmpty else { break }
            scanner.consume(data) { byte in
                byteCount += 1
                if byte == 10 {
                    builder.append(line, clipped: clipped)
                    line.removeAll(keepingCapacity: true)
                    clipped = false
                } else {
                    // Keep both ends even for a single multi-megabyte line.
                    if line.count == 8192 {
                        line.removeSubrange(2048..<6144)
                        clipped = true
                    }
                    line.append(byte)
                }
            }
        }
        if !line.isEmpty { builder.append(line, clipped: clipped) }
        let rendered = builder.finish()
        text = rendered.text
        totalLines = rendered.total
        shownLines = rendered.shown
        originalBytes = byteCount
    }
}

private enum Kind {
    case problem, warning, outcome, progress, acknowledgement, other

    // Diagnose before suppressing progress. A build phase and the enclosing
    // script can have different outcomes, so these matches never set run status.
    private static let outcomePattern = try! NSRegularExpression(pattern:
        #"(?i)^\s*(?:\*\* |[✔✘] Test run |Executed \d+ tests?|Tests?:|Test session results|Build (?:complete|succeeded)|(?:Installed|Built|Signing|Version|Git):|\d+ files? changed\b|Fast-forward|Already up to date|HEAD is now at|Preparing worktree|\[[^]]+ [0-9a-f]{7,64}\]|[0-9a-f]{7,64}\.\.[0-9a-f]{7,64}\s+.* -> |Transaction rolled back|Recovered after |Migrating:|Dockerfile:)|\b\d+ (?:tests? passed|passed|warnings?|errors?)\b"#)
    private static let progressPattern = try! NSRegularExpression(pattern:
        #"^(?:\[\s*\d+\s*[/／]\s*\d+\s*\](?: Compiling (?:module \d+|[\w./-]+\.swift)| [\w.-]+)?|\[Planning deferred tasks\]|Test Case '.+' (?:started\.|passed \([0-9.,]+ seconds\)\.)|test_\w+ \([^()\r\n]+\) \.\.\. ok)$"#)

    init(_ text: String) {
        let range = NSRange(location: 0, length: text.utf16.count)
        let diagnostic = OutputHighlight.diagnosticRole(text)
        if diagnostic == .error { self = .problem }
        else if diagnostic == .warning { self = .warning }
        // Lower-case acknowledgements are often detached test completions.
        // Keep upper-case OK as a possible final summary; never demote diagnostics.
        else if text.trimmingCharacters(in: .whitespaces) == "ok" { self = .acknowledgement }
        else if Self.progressPattern.firstMatch(in: text, range: range) != nil { self = .progress }
        else if OutputHighlight.milestoneRole(text) != nil || Self.outcomePattern.firstMatch(in: text, range: range) != nil { self = .outcome }
        else { self = .other }
    }
}

private struct Row {
    let id: Int
    let text: String
    let kind: Kind
    var end: Int
    var cost: Int { text.utf8.count + 32 }

    init(_ id: Int, _ text: String, kind: Kind) {
        self.id = id
        self.end = id
        self.text = text
        self.kind = kind
    }
}

/// A run can vary in one decimal field only. A change elsewhere (for
/// example HTTP 200 becoming 503) immediately breaks the run.
private struct Counter {
    let prefix: String
    let suffix: String
    let width: Int
    let start: Int

    static func find(_ first: String, _ second: String) -> Counter? {
        let left = first.utf8
        let right = second.utf8
        var index = left.startIndex
        var other = right.startIndex
        while index < left.endIndex && other < right.endIndex && left[index] == right[other] {
            left.formIndex(after: &index)
            right.formIndex(after: &other)
        }
        while index > left.startIndex && (48...57).contains(left[left.index(before: index)]) {
            left.formIndex(before: &index)
        }
        let digits = left[index...].prefix(while: { (48...57).contains($0) })
        guard !digits.isEmpty, digits.count <= 9, let start = Int(String(decoding: digits, as: UTF8.self)) else { return nil }
        let counter = Counter(prefix: String(decoding: left[..<index], as: UTF8.self),
                              suffix: String(decoding: left[digits.endIndex...], as: UTF8.self),
                              width: digits.count, start: start)
        return counter.matches(second, offset: 1) ? counter : nil
    }

    func matches(_ text: String, offset: Int) -> Bool {
        let number = String(start + offset)
        let padded = String(repeating: "0", count: max(0, width - number.count)) + number
        return text.utf8.elementsEqual((prefix + padded + suffix).utf8)
    }
}

private struct Builder {
    private var count = 0
    private var pending = [Row]()
    private var counter: Counter?
    private var excerpt = Excerpt()
    private var clippedLines = 0

    mutating func append(_ bytes: [UInt8], clipped: Bool) {
        count += 1
        let text: String
        if clipped {
            clippedLines += 1
            // Do not cut a UTF-8 scalar at either edge of the gap.
            var left = 2048
            var right = bytes.count - 2048
            while left > 0 && bytes[left] & 0xc0 == 0x80 { left -= 1 }
            while right < bytes.count && bytes[right] & 0xc0 == 0x80 { right += 1 }
            text = String(decoding: bytes[..<left], as: UTF8.self)
                + " [… middle of line omitted …] " + String(decoding: bytes[right...], as: UTF8.self)
            flush()
            excerpt.add(Row(count, text, kind: .problem))
            return
        }
        text = String(decoding: bytes, as: UTF8.self)
        let kind: Kind
        if let first = pending.first, counter == nil, first.text.utf8.elementsEqual(text.utf8) {
            kind = first.kind
        } else if let counter, let first = pending.first, counter.matches(text, offset: count - first.id) {
            kind = .other
        } else {
            kind = Kind(text)
            if pending.count == 1, let first = pending.first, first.kind == .other, kind == .other {
                counter = Counter.find(first.text, text)
                if counter == nil { flush() }
            } else if kind != .progress || pending.first?.kind != .progress {
                flush()
            }
        }
        // Once a run qualifies, keep replacing the last endpoint.
        if pending.count == 10 { pending.removeLast() }
        pending.append(Row(count, text, kind: kind))
    }

    private mutating func flush() {
        guard var first = pending.first, let last = pending.last else { return }
        let length = last.id - first.id + 1
        if (first.kind == .progress && length >= 4) || (counter != nil && length >= 10) {
            excerpt.add(first)
            excerpt.add(last)
        } else if length > 1 && first.text.utf8.elementsEqual(last.text.utf8) && counter == nil && first.kind != .progress {
            first.end = last.id
            excerpt.add(first)
        } else {
            for row in pending { excerpt.add(row) }
        }
        counter = nil
        pending.removeAll(keepingCapacity: true)
    }

    mutating func finish() -> (text: String, total: Int, shown: Int) {
        flush()
        return excerpt.render(total: count, clipped: clippedLines)
    }
}

// Bound retained text independently of file size. Keep early and recent
// evidence separately, so a warning flood can't evict the entire failure.
private struct Sample {
    private var first = [Row]()
    private var recent = [Row]()
    private var firstBytes = 0
    private var recentBytes = 0
    private var lastID = 0
    private let limit: Int

    init(limit: Int = 8192) { self.limit = limit }

    mutating func add(_ row: Row) {
        guard row.id > lastID else { return }
        lastID = row.id
        if firstBytes < limit {
            first.append(row)
            firstBytes += row.cost
        } else {
            recent.append(row)
            recentBytes += row.cost
            while recentBytes > limit && recent.count > 1 {
                recentBytes -= recent.removeFirst().cost
            }
        }
    }

    var rows: [Row] { first + recent }
}

private struct Excerpt {
    private var folded = [Row]()
    private var bytes = 0
    private var head = [Row]()
    private var tail = [Row]()
    private var diagnostics = Sample()
    private var warnings = Sample()
    private var outcomes = Sample()
    // Separate bounded budgets stop routine test summaries and explicit
    // user-defined sections from competing with final outcomes.
    private var suiteOutcomes = Sample(limit: 768)
    private var sections = Sample(limit: 4096)
    private var sectionRemaining = 0
    private var crashEvidence = Sample()
    private var following = 0
    private var inCompilerCrash = false
    private var warningContext = 0
    private var outcomeContext = 0
    private var isExcerpt: Bool { bytes > 16 * 1024 }

    private static let contextNoise = try! NSRegularExpression(pattern:
        #"^\s*(?:$|cd\s+|builtin-(?!.*(?:error:|warning:))|/Applications/Xcode\.app/.*(?:/usr/bin/|/Developer/usr/bin/)|Swift(?:Compile|DriverJobDiscovery|ExplicitDependencyGeneratePcm|EmitModule)\b|PruneExplicitPrecompiledModules\b)"#)

    // Compiler crashes are structured diagnostics, not ordinary context after
    // an error marker. Preserve their anchors separately from verbose arguments.
    private static let crashAnchor = try! NSRegularExpression(pattern:
        #"(?i)^\s*(?:Please submit a bug report\b|Stack dump\b|(?:\d+\.\s*)?(?:Apple Swift version|Swift version|Compiling with effective version|While emitting IR SIL function|While (?:running|evaluating|compiling)|Running pass\b)|for expression at \[|Failed frontend command:|(?:LLVM ERROR|Assertion failed):)"#)
    private static let crashFrame = try! NSRegularExpression(pattern: #"^\s*\d+\s+\S+\s+0x[0-9a-fA-F]+\b"#)

    private mutating func collectCrashEvidence(_ row: Row) {
        let range = NSRange(location: 0, length: row.text.utf16.count)
        if Self.crashAnchor.firstMatch(in: row.text, range: range) != nil {
            inCompilerCrash = true
            crashEvidence.add(row)
        } else if inCompilerCrash, Self.crashFrame.firstMatch(in: row.text, range: range) != nil {
            crashEvidence.add(row)
        }
    }

    private func usefulContext(_ row: Row, diagnostic: Bool = false) -> Bool {
        if row.kind == .problem || row.kind == .warning || row.kind == .outcome { return true }
        if row.kind == .acknowledgement { return false }
        if row.kind == .progress { return diagnostic }
        if diagnostic, row.text.hasPrefix("SwiftCompile "), row.text.utf8.count < 1024 { return true }
        return Self.contextNoise.firstMatch(in: row.text, range: NSRange(location: 0, length: row.text.utf16.count)) == nil
    }

    private mutating func collectSection(_ row: Row) {
        let text = row.text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("==="), text.hasSuffix("==="),
           text.dropFirst(3).dropLast(3).contains(where: { $0.isLetter || $0.isNumber }) {
            sections.add(row)
            sectionRemaining = 16
        } else if sectionRemaining > 0 {
            // A heading owns a short contiguous block, not the next build/test phase.
            if row.kind == .acknowledgement && sectionRemaining == 16 {
                sections.add(row)
                sectionRemaining = 0
            } else if text.isEmpty || row.kind == .progress || row.kind == .acknowledgement
                || text.hasPrefix("Test Suite ") || text.hasPrefix("Test Case ")
                || (text.hasPrefix("test_") && text.contains(" ... ")) {
                sectionRemaining = 0
            } else {
                sections.add(row)
                sectionRemaining -= 1
            }
        }
    }

    private mutating func collectOutcome(_ row: Row) {
        if row.kind == .outcome {
            let trimmed = row.text.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Executed "), trimmed.contains("with 0 failures"),
               let previous = tail.last, previous.end + 1 == row.id,
               previous.text.hasPrefix("Test Suite '"), previous.text.contains("' passed at ") {
                // Preserve the suite name with its count. Outer/bundle totals
                // matter more than the many nested successful suite summaries.
                if previous.text.hasPrefix("Test Suite 'All tests'")
                    || previous.text.contains(".xctest' passed at ") {
                    outcomes.add(previous)
                    outcomes.add(row)
                } else {
                    suiteOutcomes.add(previous)
                    suiteOutcomes.add(row)
                }
            } else {
                outcomes.add(row)
            }
            if trimmed == "App installed:" { outcomeContext = 7 }
            else if trimmed.hasPrefix("Test session results") { outcomeContext = 2 }
        } else if outcomeContext > 0 {
            outcomes.add(row)
            outcomeContext -= 1
        }
    }

    mutating func add(_ row: Row) {
        if !isExcerpt {
            bytes += row.cost
            if isExcerpt { folded.removeAll() }
            else { folded.append(row) }
        }
        collectCrashEvidence(row)
        collectSection(row)
        let closesDiagnostic = row.kind == .acknowledgement && tail.last.map {
            $0.end + 1 == row.id && ($0.kind == .problem || $0.kind == .warning)
        } == true
        if head.count < 3 { head.append(row) }
        if row.kind == .problem {
            for previous in tail.suffix(5) where usefulContext(previous, diagnostic: true) { diagnostics.add(previous) }
            following = 10
        }
        if following > 0 {
            if usefulContext(row) || closesDiagnostic { diagnostics.add(row) }
            following -= 1
        }
        if row.kind == .warning {
            for previous in tail.suffix(2) where usefulContext(previous, diagnostic: true) { warnings.add(previous) }
            warningContext = 16
        }
        if warningContext > 0 {
            if usefulContext(row) || closesDiagnostic { warnings.add(row) }
            warningContext -= 1
        }
        collectOutcome(row)
        tail.append(row)
        if tail.count > 12 { tail.removeFirst() }
    }

    func render(total: Int, clipped: Int) -> (text: String, total: Int, shown: Int) {
        var rows = folded
        if isExcerpt {
            var selected = [Int: Row]()
            for row in head + diagnostics.rows + warnings.rows + outcomes.rows + suiteOutcomes.rows + sections.rows + crashEvidence.rows + tail {
                selected[row.id] = row
            }
            let ordered = selected.values.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted { $0.id < $1.id }
            // Do not emit orphan acknowledgements from sampled context or tail.
            // An explicit section or the actual final row may still use "ok" meaningfully.
            let sectionIDs = Set(sections.rows.map(\.id))
            rows = ordered.enumerated().compactMap { index, row in
                guard row.kind == .acknowledgement, row.end != total, !sectionIDs.contains(row.id) else { return row }
                guard index > 0 else { return nil }
                let previous = ordered[index - 1]
                return previous.end + 1 == row.id && (previous.kind == .problem || previous.kind == .warning) ? row : nil
            }
        }
        var body = [String]()
        for row in rows {
            let label = row.id == row.end ? "\(row.id)" : "\(row.id)–\(row.end) ×\(row.end - row.id + 1)"
            body.append("\(label): \(row.text)")
        }
        let mode = isExcerpt ? "selected excerpts" : "folded output"
        let clipping = clipped == 0 ? "" : " · \(clipped) long lines clipped"
        let header = "[Compact · \(mode) · \(rows.count) shown of \(total) lines\(clipping) · full log saved locally]"
        return (([header] + body).joined(separator: "\n"), total, rows.count)
    }
}
