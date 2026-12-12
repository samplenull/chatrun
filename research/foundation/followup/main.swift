import Foundation

// Research-only comparison. Keep the same production floor in both additions.
let marker = try! NSRegularExpression(pattern:
    #"(?i)^(?:Git: [0-9a-f]{7,64}\b|CONFLICT \(|Automatic merge failed|Preparing worktree|HEAD is now at |\[[^]]+ [0-9a-f]{7,64}\]|\s*[0-9a-f]{7,64}\.\.[0-9a-f]{7,64}\s+.* -> |Your requirements could not be resolved|Installation failed, reverting|There (?:was|were) \d+ failures?:|Traceback \(most recent call last\):|[\w.]+(?:Error|Exception):|Migrating:|\s*SQLSTATE\[|Transaction rolled back|Dockerfile:\d+|#\d+ ERROR:|Recovered after )"#)
let progress = try! NSRegularExpression(pattern: #"^\[\d+/\d+\] Compiling "#)
let continuation = try! NSRegularExpression(pattern: #"^\s*(?:\d*\s*\||:$)"#)
let apple = try! NSRegularExpression(pattern:
    #"^(?:Undefined symbols for architecture |ld: |CodeSign |Command CodeSign failed|xcodebuild: error: Unable to find a destination|Test session results,|The following build commands failed:|\*\* (?:TEST|ARCHIVE|BUILD|ANALYZE|CLEAN) (?:FAILED|SUCCEEDED) \*\*|[✘✔] Test run with |✘ Test |Note: Some test targets reported failures:)"#)

func matches(_ pattern: NSRegularExpression, _ line: String) -> Bool {
    pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
}

func expand(_ lines: [String], _ base: Set<Int>) -> (Set<Int>, Set<Int>) {
    var anchors = Set<Int>()
    var context = Set<Int>()
    var foundDiagnostic = false
    for (i, line) in lines.enumerated() {
        let id = i + 1
        if base.contains(id), line.contains("warning:") || line.contains("error:") {
            foundDiagnostic = true
            // Swift's numbered source and note gutters may run beyond +3.
            for j in (i + 1)..<min(i + 41, lines.count) {
                if !matches(continuation, lines[j]) { break }
                context.insert(j + 1)
            }
        }
        guard matches(marker, line) || matches(apple, line) else { continue }
        anchors.insert(id)
        // Small bounded windows for records with known delimiters.
        let end = min(i + 40, lines.count)
        func span(_ start: Int, until stop: (String) -> Bool) {
            for j in max(0, start)..<end {
                if !lines[j].isEmpty { context.insert(j + 1) }
                if j > i && stop(lines[j]) { break }
            }
        }
        if line.hasPrefix("Undefined symbols") {
            span(i - 1) { $0.hasPrefix("ld:") }
        } else if line.hasPrefix("CodeSign ") {
            span(i) { $0.hasPrefix("Command ") || $0.isEmpty }
        } else if line.hasPrefix("The following build commands") {
            span(i) { $0.hasPrefix("(") || $0.isEmpty }
        } else if line.hasPrefix("xcodebuild: error: Unable to find a destination") {
            for j in (i + 1)..<end {
                if lines[j].isEmpty { continue }
                if !lines[j].hasPrefix(" ") && !lines[j].hasPrefix("\t") { break }
                context.insert(j + 1)
            }
        } else if line.hasPrefix("Test session results,") || line.hasPrefix("Note: Some test targets") {
            for j in (i + 1)..<end {
                if !lines[j].hasPrefix(" ") && !lines[j].hasPrefix("\t") { break }
                context.insert(j + 1)
            }
        } else if line.hasPrefix("✘ Test ") {
            for j in (i + 1)..<end {
                if !lines[j].hasPrefix("↳") { break }
                context.insert(j + 1)
            }
        } else if line.hasPrefix("Traceback ") {
            span(i) { !$0.isEmpty && !$0.hasPrefix(" ") }
            if i >= 2 && lines[i - 2].contains("exception") { context.insert(i - 1) }
        } else if line.hasPrefix("There ") {
            span(i) { $0.hasPrefix("Tests:") || $0 == "FAILURES!" }
        } else if line.hasPrefix("Your requirements") {
            span(i) { $0.hasPrefix("Installation failed") || $0.isEmpty }
        } else if line.hasPrefix("Migrating:") {
            span(i) { $0.hasPrefix("Transaction ") || $0.isEmpty }
        } else if line.hasPrefix("Dockerfile:") {
            span(i) { $0.hasPrefix("------") }
        } else if line.hasPrefix("#") {
            context.formUnion(max(1, id - 2)...id)
        } else if line.hasPrefix("CONFLICT") || line.contains(" -> ") {
            if i > 0 { context.insert(i) }
        } else if line.hasPrefix("[") && id < lines.count {
            context.insert(id + 1)
        }
    }
    let extended = base.union(anchors)
    if anchors.isEmpty && !foundDiagnostic {
        // Conservative fallback when little text remains after progress folding.
        var residual = Set<Int>()
        var bytes = 0
        for (i, line) in lines.enumerated() where !line.isEmpty && !matches(progress, line) {
            bytes += line.utf8.count + 1
            if bytes > 4096 || residual.count >= 40 { break }
            residual.insert(i + 1)
        }
        if bytes <= 4096 && residual.count < 40 { context.formUnion(residual) }
    }
    return (extended, extended.union(context))
}

func milliseconds(_ start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: .now).components
    return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
}

for file in CommandLine.arguments.dropFirst() {
    if file.hasSuffix(".compact") {
        let compact = try CompactOutput(file: URL(fileURLWithPath: file), runID: UUID())
        print(String(decoding: try JSONEncoder().encode(compact.text), as: UTF8.self))
        continue
    }
    if file.hasSuffix(".oversize") {
        guard case .tooLarge = try LogHighlights.prepare(file: URL(fileURLWithPath: file), failed: true)
        else { fatalError("Expected production limit") }
        print(#"{"skipped":true}"#)
        continue
    }
    let data = try Data(contentsOf: URL(fileURLWithPath: file))
    let failed = file.hasSuffix(".failed")
    let start = ContinuousClock.now
    var preparation = LogHighlights.prepare(data, failed: failed)
    let skipped: Bool
    if case .short = preparation {
        skipped = true
        // This control is successful, so extra blank rows cannot displace a failure tail.
        precondition(!failed && data.last == 10)
        preparation = LogHighlights.prepare(data + Data(repeating: 10, count: LogHighlights.minimumLines), failed: false)
    } else {
        skipped = false
    }
    guard case .ready(let plan) = preparation else { fatalError("Outside extractor limit") }
    let rulesTime = milliseconds(start)
    let lines = plan.lines.prefix(plan.lines.count - (skipped ? LogHighlights.minimumLines : 0)).map(\.text)
    let expandStart = ContinuousClock.now
    let (markers, grouped) = expand(lines, plan.required)
    let extraTime = milliseconds(expandStart)
    let result: [String: Any] = [
        "skipped": skipped, "lines": lines, "rules": plan.required.sorted(),
        "markers": markers.sorted(), "grouped": grouped.sorted(),
        "eligible": plan.chunks.flatMap { $0.map(\.number) }, "partial": plan.isPartial,
        "rulesMS": rulesTime, "extraMS": extraTime, "previewLimit": RunStore.previewLimit
    ]
    print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
}
