import AppKit
import Penumbra

let app = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 710, height: 450),
                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
window.title = "ChatRun research · Penumbra · Editor only"
let editor = Penumbra.TextView(frame: window.contentView!.bounds)
editor.isLineWrappingEnabled = true
editor.isMetalRenderingEnabled = true
let fixture = (1...5000).map { "[\($0)/5000] Compiling 👩🏽‍💻 · café · 日本語" }.joined(separator: "\n")
editor.text = fixture
window.contentView = editor
window.center()
window.makeKeyAndOrderFront(nil)
let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                       object: window, queue: .main) { _ in exit(0) }
DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
    print("Metal active:", editor.isMetalRenderingActive, "atlas bytes:", editor.metalGlyphAtlasBytes)
    if CommandLine.arguments.contains("--check") {
        exit(editor.text == fixture && editor.isMetalRenderingActive ? 0 : 1)
    }
}
app.run()
