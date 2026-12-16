import Foundation

public struct ShellSyntaxDiagnostic: LocalizedError, Equatable {
    public let message: String
    public let line: Int?
    public var errorDescription: String? { message }

    public init(message: String, line: Int?) {
        self.message = message
        self.line = line
    }

    private static let linePattern = try! NSRegularExpression(pattern: #"^(?:[^:\r\n]+):([1-9][0-9]*):"#)

    public static func fromZsh(_ output: String) -> Self {
        let detail = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Invalid input."
        let source = detail as NSString
        let match = linePattern.firstMatch(in: detail, range: NSRange(location: 0, length: source.length))
        let line = match.flatMap { Int(source.substring(with: $0.range(at: 1))) }
        return Self(message: "Shell syntax: " + String(detail.prefix(200)), line: line)
    }

    /// TextKit uses UTF-16 offsets. Never guess a location for an unlocated
    /// error or for an EOF beyond the last nonempty source line.
    public func lineRange(in script: String) -> NSRange? {
        guard let line, line > 0 else { return nil }
        let source = script as NSString
        var offset = 0
        var current = 1
        while offset < source.length {
            var start = 0, end = 0, contentsEnd = 0
            source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: offset, length: 0))
            if current == line {
                guard contentsEnd > start else { return nil }
                return NSRange(location: start, length: contentsEnd - start)
            }
            guard end > offset else { return nil }
            offset = end
            current += 1
        }
        return nil
    }
}
