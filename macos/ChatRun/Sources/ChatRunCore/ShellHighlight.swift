import Foundation

public enum ShellHighlight {
    public enum Kind: Equatable {
        case comment, string, variable, keyword, command, option, number, op
    }

    public struct Token: Equatable {
        public let kind: Kind
        public let range: NSRange
    }

    // A deliberately lightweight lexical highlighter, not a shell parser.
    // Ranges use UTF-16 to match TextKit. Quoted strings and comments are
    // matched before other tokens, so operators inside them are not colored.
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<comment>(?<![^\s;|&()<>])[#][^\r\n]*)|(?<single>'[^']*(?:'|$))|(?<double>"(?:\\[\s\S]|[^"\\])*(?:"|$))|(?<escape>\\[\s\S])|(?<variable>\$(?:\{[^}\r\n]*\}|[A-Za-z_][A-Za-z0-9_]*|[0-9?#!@*$-]))|(?<operator>&&|\|\||<<-?|>>|[;|&<>()])|(?<newline>\r\n|\n|\r)|(?<word>[^\s"'\\$;|&<>()]+)|(?<dollar>\$)"#)
    private static let interpolation = try! NSRegularExpression(pattern:
        #"(?<!\\)\$(?:\{[^}\r\n]*\}|[A-Za-z_][A-Za-z0-9_]*|[0-9?#!@*$-])"#)
    private static let assignment = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_]*="#)
    private static let number = try! NSRegularExpression(pattern: #"^[0-9]+(?:\.[0-9]+)?$"#)
    private static let keywords: Set<String> = [
        "if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done",
        "case", "esac", "in", "function", "select", "time", "coproc", "!", "{", "}",
        "return", "break", "continue", "export", "local", "readonly", "typeset"
    ]
    private static let restart: Set<String> = ["if", "then", "elif", "else", "do", "while", "until", "time", "!", "{"]

    public static func tokens(in script: String) -> [Token] {
        // Match the editor's supported input size; never spend time
        // highlighting an oversized paste that cannot execute.
        guard script.utf8.count <= 60 * 1024 else { return [] }
        let source = script as NSString
        let whole = NSRange(location: 0, length: source.length)
        var tokens: [Token] = []
        var expectsCommand = true
        var previousEnd = 0
        func add(_ kind: Kind, _ range: NSRange) {
            tokens.append(Token(kind: kind, range: range))
        }
        pattern.enumerateMatches(in: script, range: whole) { match, _, _ in
            guard let match else { return }
            func has(_ group: String) -> Bool { match.range(withName: group).location != NSNotFound }
            let range = match.range
            let word = source.substring(with: range)
            let adjacent = previousEnd == range.location
            previousEnd = NSMaxRange(range)
            if has("comment") {
                add(.comment, range)
            } else if has("single") || has("double") {
                add(.string, range)
                if has("double") {
                    interpolation.enumerateMatches(in: script, range: range) { item, _, _ in
                        if let item { add(.variable, item.range) }
                    }
                }
                expectsCommand = false
            } else if has("variable") {
                add(.variable, range)
                expectsCommand = false
            } else if has("operator") {
                add(.op, range)
                if [";", "&&", "||", "|", "&", "("].contains(word) { expectsCommand = true }
            } else if has("newline") {
                expectsCommand = true
            } else if has("word") {
                if keywords.contains(word) && expectsCommand {
                    add(.keyword, range)
                    expectsCommand = restart.contains(word)
                } else if let prefix = assignment.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)),
                          expectsCommand {
                    add(.variable, NSRange(location: range.location, length: prefix.range.length - 1))
                    add(.op, NSRange(location: range.location + prefix.range.length - 1, length: 1))
                    if prefix.range.length < range.length {
                        add(.string, NSRange(location: range.location + prefix.range.length, length: range.length - prefix.range.length))
                    }
                } else if expectsCommand {
                    add(.command, range)
                    expectsCommand = false
                } else if !adjacent && word.hasPrefix("-") && word.count > 1 {
                    add(.option, range)
                } else if number.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) != nil {
                    add(.number, range)
                }
            }
        }
        return tokens
    }
}
