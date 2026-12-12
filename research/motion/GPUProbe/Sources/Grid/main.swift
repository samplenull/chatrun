import AppKit
import SwiftTerm

// Deliberately fixed ASCII rows. No emulator, escape processing, PTY or stdin.
@MainActor
final class Log: TerminalExternalFrameSource {
    let rows = TerminalRowStore()
    let frame = TerminalExternalFrame(columns: 72, rows: 20, topLine: 0, cursorLine: 0,
        cursorColumn: 0, cursorVisible: false, cursorStyle: .steadyBlock,
        isAlternateBuffer: false, palette: TerminalExternalFrame.makePalette())
    var lines: [BufferLine] = []

    init() {
        for i in 0..<20 {
            let row = rows.makeLine(columns: 72)
            let style = Attribute(foreground: .trueColor(red: 128, green: 220, blue: 192),
                                  background: .defaultColor, style: [])
            for (x, cell) in "[\(4981+i)/5000] Compiling module \(4981+i)".enumerated() {
                rows.setCell(row, column: x, text: String(cell), width: 1, attribute: style)
            }
            lines.append(row)
        }
    }
    func withFrame(_ body: (TerminalExternalFrame, TerminalRowStore, (Int) -> BufferLine?) -> Void) {
        body(frame, rows) { self.lines.indices.contains($0) ? self.lines[$0] : nil }
    }
}

let app = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 400),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "ChatRun research · SwiftTerm · External frame only"
let view = TerminalRenderView(frame: window.contentView!.bounds, font: .monospacedSystemFont(ofSize: 15, weight: .regular))
let source = Log()
view.frameSource = source
window.contentView = view
window.center()
window.makeKeyAndOrderFront(nil)
try view.setUseMetal(true)
view.requestRedraw()
let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                       object: window, queue: .main) { _ in exit(0) }
DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
    print("SwiftTerm Metal active:", view.isUsingMetalRenderer)
    if CommandLine.arguments.contains("--check") { exit(view.isUsingMetalRenderer ? 0 : 1) }
}
withExtendedLifetime(source) { app.run() }
