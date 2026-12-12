import AppKit
import Neon
import SwiftTreeSitter
import TreeSitterBash

// Standalone editing only. No clipboard capture, shell, file access or project registry.
let app = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400),
                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
window.title = "ChatRun research · Neon / Bash · Editing only"
window.isReleasedWhenClosed = false
let scroll = NSTextView.scrollableTextView()
let editor = scroll.documentView as! NSTextView
_ = editor.layoutManager // Same TextKit 1 path as ChatRun Input
editor.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
editor.isRichText = false
editor.allowsUndo = true
editor.isAutomaticQuoteSubstitutionEnabled = false
editor.textContainerInset = NSSize(width: 16, height: 16)
window.contentView = scroll
window.center()
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(editor)
// Keep categories disjoint. The stock @constant predicate masked command color in this probe.
let bash = Language(tree_sitter_bash())
let rules = """
(command_name) @function
(comment) @comment
[(string) (raw_string) (heredoc_body)] @string
(variable_name) @property
["if" "then" "else" "fi" "for" "in" "do" "done" "while"] @keyword
"""
let query = try Query(language: bash, data: Data(rules.utf8))
let language = LanguageConfiguration(bash, name: "Bash", queries: [.highlights: query])
let highlighter = try TextViewHighlighter(textView: editor, configuration: .init(
    languageConfiguration: language,
    attributeProvider: { token in
        let colors: [String: NSColor] = ["function": .systemTeal, "string": .systemGreen,
            "keyword": .systemPurple, "comment": .secondaryLabelColor, "property": .systemOrange]
        return [.foregroundColor: colors[token.name] ?? NSColor.labelColor]
    }, locationTransformer: { _ in nil }))
let source = """
# Bash · café 🧪
for name in one two; do
  printf '%s' "$name"
done
cat <<'END'
literal $name
END
"""
editor.string = source
editor.setSelectedRange(NSRange(location: 0, length: 0))
let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                       object: window, queue: .main) { _ in exit(0) }
if CommandLine.arguments.contains("--check") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        precondition(editor.string == source)
        let index = (source as NSString).range(of: "printf").location
        let ink = editor.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        print("Bash command color:", ink as Any)
        guard ink == NSColor.systemTeal else { exit(2) }
        editor.insertText("# edit 🐚", replacementRange: NSRange(location: 0, length: 0))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            precondition(editor.string.hasPrefix("# edit 🐚"))
            editor.undoManager?.undo()
            precondition(editor.string == source)
            print("Neon Bash highlighting, Unicode edit and undo OK")
            exit(0)
        }
    }
}
withExtendedLifetime(highlighter) { app.run() }
