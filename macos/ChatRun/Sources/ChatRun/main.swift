import AppKit
import Carbon
import SwiftUI
import ChatRunCore

private enum Shortcut: Int, CaseIterable {
    case optionCommandR, controlOptionCommandR, controlOptionCommandSpace
    var title: String {
        switch self {
        case .optionCommandR: return "⌥⌘R"
        case .controlOptionCommandR: return "⌃⌥⌘R"
        case .controlOptionCommandSpace: return "⌃⌥⌘Space"
        }
    }
    var key: UInt32 { self == .controlOptionCommandSpace ? UInt32(kVK_Space) : UInt32(kVK_ANSI_R) }
    var modifiers: UInt32 {
        UInt32(optionKey | cmdKey | (self == .optionCommandR ? 0 : controlKey))
    }
}

private final class HotKey {
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var nextID: UInt32 = 0
    private var activeID: UInt32 = 0
    var onCapture: (() -> Void)?

    init() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                  eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, identifier.signature == 0x4354524E,
                  identifier.id == owner.activeID else { return OSStatus(eventNotHandledErr) }
            owner.onCapture?()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr { handler = nil }
    }

    func register(_ shortcut: Shortcut) -> OSStatus {
        guard handler != nil else { return OSStatus(eventNotHandledErr) }
        nextID &+= 1
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.key, shortcut.modifiers,
            EventHotKeyID(signature: 0x4354524E, id: nextID),
            GetApplicationEventTarget(), 0, &candidate)
        guard status == noErr, let candidate else { return status }
        if let registration { UnregisterEventHotKey(registration) }
        registration = candidate
        activeID = nextID
        return noErr
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private final class WorkspaceWindow: NSWindow {
    var onDismiss: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
}

private struct PaneHeading: View {
    let title: String
    let detail: String
    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .frame(maxWidth: .infinity)
    }
}

private final class Pane: NSViewController {
    let editor = NSTextView()
    let heading: String
    let detail: String
    let editable: Bool

    init(_ heading: String, detail: String, editable: Bool) {
        self.heading = heading
        self.detail = detail
        self.editable = editable
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        let header = NSHostingView(rootView: PaneHeading(title: heading, detail: detail))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        editor.frame = NSRect(origin: .zero, size: NSSize(width: 400, height: 300))
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isEditable = editable
        editor.isSelectable = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.allowsUndo = editable
        scroll.documentView = editor
        let surface = NSVisualEffectView()
        surface.material = .contentBackground
        surface.blendingMode = .withinWindow
        surface.state = .followsWindowActiveState
        for child in [header as NSView, surface, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 36),
            surface.topAnchor.constraint(equalTo: header.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            surface.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: surface.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        view = root
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    private let hotKey = HotKey()
    private var shortcut: Shortcut?
    private var statusItem: NSStatusItem!
    private var workspace: WorkspaceWindow?
    private var previousApp: NSRunningApplication?
    private let input = Pane("Input", detail: "Editable clipboard", editable: true)
    private let output = Pane("Output", detail: "Runner not connected", editable: false)
    private let footer = NSTextField(labelWithString: "Capture a shell snippet to begin.")
    private var captured = false
    private var clipboardError: String?
    private var keyMonitor: Any?
    private var isDev: Bool { Bundle.main.bundleIdentifier == "com.samplenull.chatrun.dev" }
    private var appTitle: String { isDev ? "ChatRun Dev" : "ChatRun" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: appTitle)
        if isDev {
            statusItem.button?.imagePosition = .imageLeft
            statusItem.button?.title = " DEV"
        }
        hotKey.onCapture = { [weak self] in self?.capture(nil) }
        let saved = UserDefaults.standard.object(forKey: "shortcut") as? Int
        let preferred = saved.flatMap(Shortcut.init(rawValue:)) ?? (isDev ? .controlOptionCommandR : .optionCommandR)
        let result = hotKey.register(preferred)
        if result == noErr { shortcut = preferred }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, event.window === self.workspace else { return event }
            self.dismiss()
            return nil
        }
        rebuildMenu()
        if result != noErr {
            reportHotKeyFailure(preferred, status: result)
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        menu.addItem(item("Capture Clipboard", #selector(capture(_:))))
        menu.addItem(item("Show Workspace", #selector(resume(_:))))
        let shortcuts = NSMenuItem(title: "Global Shortcut", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for choice in Shortcut.allCases {
            let option = item(choice.title, #selector(changeShortcut(_:)))
            option.tag = choice.rawValue
            option.state = shortcut == choice ? .on : .off
            choices.addItem(option)
        }
        shortcuts.submenu = choices
        menu.addItem(shortcuts)
        if shortcut == nil {
            let message = NSMenuItem(title: "Shortcut unavailable", action: nil, keyEquivalent: "")
            message.isEnabled = false
            menu.addItem(message)
        }
        menu.addItem(.separator())
        menu.addItem(item("About \(appTitle)", #selector(showAbout(_:))))
        menu.addItem(item("Quit \(appTitle)", #selector(quit(_:)), key: "q"))
        statusItem.menu = menu
    }

    @objc private func changeShortcut(_ sender: NSMenuItem) {
        guard let choice = Shortcut(rawValue: sender.tag), choice != shortcut else { return }
        let status = hotKey.register(choice)
        guard status == noErr else { reportHotKeyFailure(choice, status: status); return }
        shortcut = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "shortcut")
        rebuildMenu()
    }

    private func reportHotKeyFailure(_ choice: Shortcut, status: OSStatus) {
        let alert = NSAlert()
        alert.messageText = "Could not register \(choice.title)"
        alert.informativeText = "macOS returned \(status). The shortcut may already be in use. Choose another in the menu bar. Clipboard capture is still available there."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func makeWindow() -> WorkspaceWindow {
        let window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 550),
                                     styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                     backing: .buffered, defer: false)
        window.title = appTitle
        window.minSize = NSSize(width: 640, height: 330)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.onDismiss = { [weak self] in self?.dismiss() }
        window.animationBehavior = .utilityWindow
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = "WorkspaceSplit"
        for pane in [input, output] {
            let item = NSSplitViewItem(viewController: pane)
            item.minimumThickness = 240
            item.canCollapse = false
            split.addSplitViewItem(item)
        }
        let controller = NSViewController()
        let background = NSVisualEffectView()
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        controller.view = background
        controller.addChild(split)
        let splitContent = split.view
        splitContent.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.font = .systemFont(ofSize: 12)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingMiddle
        footer.setAccessibilityLabel("Input context and validation")
        background.addSubview(splitContent)
        background.addSubview(footer)
        NSLayoutConstraint.activate([
            splitContent.topAnchor.constraint(equalTo: background.topAnchor),
            splitContent.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            splitContent.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            splitContent.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -10)
        ])
        window.contentViewController = controller
        window.setFrameAutosaveName("WorkspaceWindow")
        input.editor.delegate = self
        return window
    }

    private func showWorkspace() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
        if workspace == nil { workspace = makeWindow() }
        guard let window = workspace else { return }
        if !window.isVisible {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                let area = screen.visibleFrame
                let size = window.frame.size
                window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(input.editor)
    }

    @objc private func capture(_ sender: Any?) {
        let snapshot = NSPasteboard.general.string(forType: .string)
        showWorkspace()
        clipboardError = snapshot == nil ? "Clipboard has no readable text." : nil
        input.editor.string = snapshot ?? ""
        input.editor.undoManager?.removeAllActions()
        input.editor.setSelectedRange(NSRange(location: 0, length: 0))
        input.editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        output.editor.string = ""
        captured = true
        refreshContext()
    }

    @objc private func resume(_ sender: Any?) { showWorkspace() }

    func textDidChange(_ notification: Notification) {
        clipboardError = nil
        captured = true
        refreshContext()
    }

    private func refreshContext() {
        guard captured else { return }
        let script = input.editor.string
        if let clipboardError { footer.stringValue = clipboardError; return }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            footer.stringValue = "Input is empty."; return
        }
        guard script.utf8.count <= 60 * 1024 else {
            footer.stringValue = "Input exceeds 60 KiB."; return
        }
        do {
            let headers = try Headers.parse(script)
            let parts = [headers.project.map { "Project: " + $0 },
                         headers.worktree.map { "Worktree: " + $0 },
                         headers.branch.map { "Branch: " + $0 }].compactMap { $0 }
            footer.stringValue = parts.isEmpty ? "No project header · Execution not available in this build."
                : parts.joined(separator: "  ·  ") + "  ·  Unresolved"
        } catch { footer.stringValue = error.localizedDescription }
    }

    private func dismiss() {
        workspace?.orderOut(nil)
        if let previousApp, !previousApp.isTerminated {
            previousApp.activate()
        }
        previousApp = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }

    @objc private func showAbout(_ sender: Any?) {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "development"
        let build = info["CFBundleVersion"] as? String ?? "unbundled"
        let revision = info["ChatRunGitCommit"] as? String ?? "unknown"
        let time = info["ChatRunBuiltAt"] as? String ?? "unknown"
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: appTitle,
            .applicationVersion: version,
            .version: build,
            .credits: NSAttributedString(string: "Git: \(revision)\nBuilt: \(time)\nNative UI foundation — execution not connected.")
        ])
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }
}

let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
