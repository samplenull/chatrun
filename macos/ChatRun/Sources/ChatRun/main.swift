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
    private let scroll = NSTextView.scrollableTextView()
    let headerActions = NSStackView()
    var editor: NSTextView { scroll.documentView as! NSTextView }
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
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerActions.orientation = .horizontal
        headerActions.alignment = .centerY
        headerActions.spacing = 7
        headerActions.setContentHuggingPriority(.required, for: .horizontal)
        let header = NSStackView(views: [title, spacer, headerActions])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 14, height: 12)
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.drawsBackground = true
        editor.backgroundColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return dark ? NSColor(srgbRed: 0.105, green: 0.115, blue: 0.13, alpha: 1) : .textBackgroundColor
        }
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
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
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

    func display(_ value: NSAttributedString) {
        guard let storage = editor.textStorage else { return }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let following = editor.bounds.maxY - clip.bounds.maxY < 28
        let selection = editor.selectedRange()
        let oldLength = storage.length
        if oldLength <= value.length,
           storage.string == (value.string as NSString).substring(to: oldLength),
           storage.isEqual(to: value.attributedSubstring(from: NSRange(location: 0, length: oldLength))) {
            if value.length > oldLength {
                storage.append(value.attributedSubstring(from: NSRange(location: oldLength, length: value.length - oldLength)))
            }
        } else {
            storage.setAttributedString(value)
        }
        editor.setSelectedRange(NSRange(location: min(selection.location, storage.length),
                                       length: min(selection.length, max(0, storage.length - min(selection.location, storage.length)))))
        if following { editor.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
        else { clip.scroll(to: origin); scroll.reflectScrolledClipView(clip) }
    }
}

private enum Appearance: Int, CaseIterable {
    case system, light, dark
    var title: String { ["System", "Light", "Dark"][rawValue] }
    var value: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, NSToolbarDelegate {
    private let hotKey = HotKey()
    private var shortcut: Shortcut?
    private var statusItem: NSStatusItem!
    private var workspace: WorkspaceWindow?
    private var previousApp: NSRunningApplication?
    private let input = Pane("Input", detail: "", editable: true)
    private let output = Pane("Output", detail: "", editable: false)
    private let runButton = NSButton(title: "Run", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy & Close", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let historyPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "Ready")
    private let spinner = NSProgressIndicator()
    private var runStore: RunStore?
    private var runner: ShellRunner?
    private var runStoreError: String?
    private var records: [RunRecord] = []
    private var running = false
    private var activeRecord: RunRecord?
    private var currentRecord: RunRecord?
    private var currentData = Data()
    private var currentTruncated = false
    private var inspection: RunRecord?
    private var inspectionData = Data()
    private var inspectionTruncated = false
    private var savedDraft: String?
    private var elapsedTimer: Timer?
    private var completionFocus = false
    private var launchTime: Date?
    private var modalDepth = 0
    private var rawCopyInProgress = false
    private var historyHint: String?
    private let runID = NSToolbarItem.Identifier("run")
    private let copyID = NSToolbarItem.Identifier("copy")
    private let captureID = NSToolbarItem.Identifier("capture")
    private let rawID = NSToolbarItem.Identifier("raw")
    private let logID = NSToolbarItem.Identifier("log")
    private let footer = NSTextField(labelWithString: "Capture a shell snippet to begin.")
    private let chooseButton = NSButton(title: "Choose Folder…", target: nil, action: nil)
    private let createButton = NSButton(title: "Create Worktree…", target: nil, action: nil)
    private let contextQueue = DispatchQueue(label: "chatrun.context", qos: .userInitiated)
    private var projects: [String: Project] = [:]
    private var registryError: String?
    private var chosen: String?
    private var target: Target?
    private var lastHeaders: Headers?
    private var pending: DispatchWorkItem?
    private var revision = 0
    private var creating = false
    private var appearance: Appearance = .system
    private let fontSizes = [12, 13, 14, 15, 16, 18, 20, 22]
    private var fontSize = 15
    private var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appTitle, isDirectory: true)
    }
    private var store: ProjectStore { ProjectStore(directory: supportDirectory) }
    private var captured = false
    private var clipboardError: String?
    private var keyMonitor: Any?
    private var isDev: Bool { Bundle.main.bundleIdentifier == "com.samplenull.chatrun.dev" }
    private var appTitle: String { isDev ? "ChatRun Dev" : "ChatRun" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        appearance = Appearance(rawValue: UserDefaults.standard.integer(forKey: "appearance")) ?? .system
        NSApp.appearance = appearance.value
        let savedSize = UserDefaults.standard.integer(forKey: "editorFontSize")
        if fontSizes.contains(savedSize) { fontSize = savedSize }
        do { projects = try store.load() } catch { registryError = error.localizedDescription }
        let directory = supportDirectory
        contextQueue.async {
            let result = Result { () -> (RunStore, [RunRecord]) in
                let store = try RunStore(directory: directory)
                return (store, store.history())
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let (store, records)):
                    self.runStore = store
                    self.records = records
                    self.runner = ShellRunner(store: store) { [weak self] event in
                        DispatchQueue.main.async { self?.handleRunEvent(event) }
                    }
                case .failure(let error): self.runStoreError = error.localizedDescription
                }
                self.rebuildHistory()
                self.updateActions()
            }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = StatusGlyph.image(dev: isDev)
        statusItem.button?.toolTip = appTitle
        statusItem.button?.setAccessibilityLabel(appTitle)
        hotKey.onCapture = { [weak self] in self?.capture(nil) }
        let saved = UserDefaults.standard.object(forKey: "shortcut") as? Int
        let preferred = saved.flatMap(Shortcut.init(rawValue:)) ?? (isDev ? .controlOptionCommandR : .optionCommandR)
        let result = hotKey.register(preferred)
        if result == noErr { shortcut = preferred }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.workspace, event.window === window,
                  window.attachedSheet == nil, self.modalDepth == 0 else { return event }
            if event.keyCode == 53 { self.dismiss(); return nil }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .intersection([.command, .shift, .control, .option])
            if event.keyCode == 36 || event.keyCode == 76 {
                if mods == [.command, .shift] { self.copyAndClose(nil); return nil }
                if mods == [.command] { self.runCommand(nil); return nil }
                if mods.isEmpty, self.completionFocus, self.copyButton.isEnabled,
                   window.firstResponder !== self.input.editor {
                    self.copyAndClose(nil); return nil
                }
            }
            return event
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
        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearances = NSMenu()
        for choice in Appearance.allCases {
            let option = item(choice.title, #selector(changeAppearance(_:)))
            option.tag = choice.rawValue
            option.state = appearance == choice ? .on : .off
            appearances.addItem(option)
        }
        appearanceItem.submenu = appearances
        menu.addItem(appearanceItem)
        let fontItem = NSMenuItem(title: "Editor Font Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for size in fontSizes {
            let option = item("\(size) pt", #selector(changeFontSize(_:)))
            option.tag = size
            option.state = fontSize == size ? .on : .off
            sizes.addItem(option)
        }
        fontItem.submenu = sizes
        menu.addItem(fontItem)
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

    @objc private func changeFontSize(_ sender: NSMenuItem) {
        guard fontSizes.contains(sender.tag) else { return }
        fontSize = sender.tag
        UserDefaults.standard.set(fontSize, forKey: "editorFontSize")
        applyFontSize()
        rebuildMenu()
    }

    private func applyFontSize() {
        for pane in [input, output] {
            pane.editor.font = .monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        }
        if captured { highlightScript(input.editor.string) }
        if workspace != nil { renderCurrentOutput() }
    }

    @objc private func changeAppearance(_ sender: NSMenuItem) {
        guard let choice = Appearance(rawValue: sender.tag) else { return }
        appearance = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "appearance")
        NSApp.appearance = choice.value
        if captured { highlightScript(input.editor.string) }
        rebuildMenu()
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
        let window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 500),
                                     styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                     backing: .buffered, defer: false)
        window.title = appTitle
        window.minSize = NSSize(width: 640, height: 330)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.onDismiss = { [weak self] in self?.dismiss() }
        window.animationBehavior = .utilityWindow
        window.level = .floating
        window.toolbarStyle = .unified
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
        configureExecutionControls()
        input.headerActions.addArrangedSubview(historyPicker)
        output.headerActions.addArrangedSubview(spinner)
        output.headerActions.addArrangedSubview(statusLabel)
        output.headerActions.addArrangedSubview(stopButton)
        let toolbar = NSToolbar(identifier: "ChatRunWorkspace")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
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
        chooseButton.target = self
        chooseButton.action = #selector(chooseFolder(_:))
        createButton.target = self
        createButton.action = #selector(createWorktree(_:))
        for button in [chooseButton, createButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.isEnabled = false
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let bar = NSStackView(views: [footer, chooseButton, createButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(bar)
        NSLayoutConstraint.activate([
            splitContent.topAnchor.constraint(equalTo: background.topAnchor),
            splitContent.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            splitContent.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            splitContent.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
            bar.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            bar.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -10)
        ])
        window.contentViewController = controller
        window.setFrameAutosaveName("WorkspaceWindow")
        input.editor.delegate = self
        applyFontSize()
        rebuildHistory()
        updateActions()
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
        if completionFocus && copyButton.isEnabled { window.makeFirstResponder(copyButton) }
        else if !running { window.makeFirstResponder(input.editor) }
        updateElapsedTimer()
    }

    @objc private func capture(_ sender: Any?) {
        if creating || running || rawCopyInProgress || modalDepth > 0 || workspace?.attachedSheet != nil { showWorkspace(); return }
        let snapshot = NSPasteboard.general.string(forType: .string)
        showWorkspace()
        clipboardError = snapshot == nil ? "Clipboard has no readable text." : nil
        input.editor.string = snapshot ?? ""
        input.editor.undoManager?.removeAllActions()
        input.editor.setSelectedRange(NSRange(location: 0, length: 0))
        input.editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        clearResult()
        inspection = nil
        savedDraft = nil
        input.editor.isEditable = true
        rebuildHistory()
        captured = true
        chosen = nil
        lastHeaders = nil
        refreshContext()
    }

    @objc private func resume(_ sender: Any?) { showWorkspace() }

    func textDidChange(_ notification: Notification) {
        guard !running, !creating, inspection == nil else { return }
        if currentRecord != nil { clearResult() }
        completionFocus = false
        clipboardError = nil
        captured = true
        refreshContext()
    }

    private func refreshContext() {
        pending?.cancel()
        revision += 1
        let token = revision
        target = nil
        historyHint = nil
        updateActions()
        chooseButton.isEnabled = false
        createButton.isEnabled = false
        guard captured, !creating, !running, inspection == nil else { return }
        let script = input.editor.string
        highlightScript(script)
        if let clipboardError { footer.stringValue = clipboardError; return }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            footer.stringValue = "Input is empty."; return
        }
        guard script.utf8.count <= 60 * 1024 else {
            footer.stringValue = "Input exceeds 60 KiB."; return
        }
        if let registryError { footer.stringValue = "Project registry unavailable: " + registryError; return }
        do {
            let headers = try Headers.parse(script)
            if lastHeaders != headers { chosen = nil }
            lastHeaders = headers
            let entry = headers.project.flatMap { projects[Context.alias($0)] }
            chooseButton.title = headers.project == nil ? "Choose Folder…" : (entry == nil ? "Register Project…" : "Choose Worktree…")
            chooseButton.isEnabled = true
            footer.stringValue = "Resolving context…"
            let registry = projects
            let selected = chosen
            let work = DispatchWorkItem { [weak self] in
                let result = Result { try Context.resolve(headers, projects: registry, chosen: selected) }
                let syntax = Result { try Context.validateScript(script) }
                DispatchQueue.main.async {
                    guard let self, self.revision == token, !self.creating else { return }
                    switch result {
                    case .success(let resolved):
                        let label = [headers.project, resolved.path, resolved.branch].compactMap { $0 }.joined(separator: "  ·  ")
                        switch syntax {
                        case .success:
                            self.target = resolved
                            let fingerprint = RunRecord.fingerprint(script: script, target: resolved)
                            if let previous = self.records.first(where: { !$0.status.active && $0.fingerprint == fingerprint }) {
                                self.historyHint = self.lastRunDescription(previous)
                            }
                            self.footer.stringValue = [Context.formatWarning(script), label, self.historyHint].compactMap { $0 }.joined(separator: "  ·  ")
                        case .failure(let error):
                            self.footer.stringValue = label + "  ·  " + error.localizedDescription
                        }
                        self.footer.toolTip = self.footer.stringValue
                    case .failure(let error):
                        self.footer.stringValue = error.localizedDescription
                        self.footer.toolTip = error.localizedDescription
                        self.createButton.isEnabled = entry?.common != nil && headers.branch != nil
                    }
                    self.updateActions()
                }
            }
            pending = work
            contextQueue.asyncAfter(deadline: .now() + 0.18, execute: work)
        } catch { footer.stringValue = error.localizedDescription }
    }

    // Temporary attributes leave the literal script, selection and undo history intact.
    private func highlightScript(_ script: String) {
        guard let layout = input.editor.layoutManager else { return }
        let whole = NSRange(location: 0, length: (script as NSString).length)
        guard whole.length > 0 else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        for token in ShellHighlight.tokens(in: script) {
            layout.addTemporaryAttribute(.foregroundColor, value: SyntaxPalette.color(token.kind),
                                         forCharacterRange: token.range)
        }
    }

    @objc private func chooseFolder(_ sender: Any?) {
        guard !creating, !running, inspection == nil, let headers = try? Headers.parse(input.editor.string), let window = workspace else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let existing = headers.project.flatMap { projects[Context.alias($0)] }
        if let existing { panel.directoryURL = URL(fileURLWithPath: existing.root) }
        let token = revision
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let path = panel.url?.path, self.revision == token else { return }
            self.setBusy(true)
            let registry = self.projects
            let store = self.store
            self.contextQueue.async {
                let result = Result { () -> ([String: Project], String) in
                    let directory = try Context.directory(path)
                    var updated = registry
                    if let name = headers.project {
                        let key = Context.alias(name)
                        if let existing {
                            let resolved = try Context.resolve(headers, projects: registry, chosen: directory)
                            guard resolved.path == directory else { throw ContextError("Chosen directory does not match registered project and headers.") }
                            guard existing.common == resolved.common else { throw ContextError("Repository identity mismatch.") }
                        } else {
                            updated[key] = try Context.register(name: name, selected: directory)
                            try store.save(updated)
                        }
                    }
                    return (updated, directory)
                }
                DispatchQueue.main.async {
                    self.setBusy(false)
                    switch result {
                    case .success(let (updated, directory)):
                        self.projects = updated
                        self.chosen = directory
                        self.refreshContext()
                    case .failure(let error):
                        self.refreshContext()
                        self.presentError(error)
                    }
                }
            }
        }
    }

    @objc private func createWorktree(_ sender: Any?) {
        guard !creating, !running, inspection == nil, let headers = try? Headers.parse(input.editor.string),
              let name = headers.project, let branch = headers.branch,
              let entry = projects[Context.alias(name)], let window = workspace else { return }
        let panel = NSSavePanel()
        panel.title = "New Git Worktree"
        panel.prompt = "Choose Path"
        panel.canCreateDirectories = true
        let root = URL(fileURLWithPath: entry.root)
        if let wanted = headers.worktree, wanted.hasPrefix("/") || wanted.hasPrefix("~/") {
            let url = URL(fileURLWithPath: (wanted as NSString).expandingTildeInPath)
            panel.directoryURL = url.deletingLastPathComponent()
            panel.nameFieldStringValue = url.lastPathComponent
        } else {
            panel.directoryURL = root.deletingLastPathComponent()
            panel.nameFieldStringValue = headers.worktree ?? root.lastPathComponent + "-" + branch.replacingOccurrences(of: "/", with: "-")
        }
        let token = revision
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path, self.revision == token else { return }
            self.setBusy(true)
            self.contextQueue.async {
                let remotes = Result { try Context.availableTrackingRemotes(project: entry, branch: branch) }
                DispatchQueue.main.async {
                    switch remotes {
                    case .failure(let error): self.setBusy(false); self.refreshContext(); self.presentError(error)
                    case .success(let names):
                        let alert = NSAlert()
                        alert.messageText = "Create Git worktree?"
                        alert.informativeText = "Project: \(name)\nBranch: \(branch)\nPath: \(path)\n\nThis changes Git state but does not run the clipboard script."
                        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
                        if !names.isEmpty {
                            picker.addItems(withTitles: names)
                            alert.accessoryView = picker
                            alert.informativeText += "\nCreate a local tracking branch from the selected fetched remote."
                        }
                        alert.addButton(withTitle: "Create")
                        alert.addButton(withTitle: "Cancel")
                        alert.beginSheetModal(for: window) { response in
                            guard response == .alertFirstButtonReturn else { self.setBusy(false); self.refreshContext(); return }
                            let remote = names.isEmpty ? nil : picker.titleOfSelectedItem
                            self.contextQueue.async {
                                let result = Result { try Context.createWorktree(project: entry, headers: headers, destination: path, remote: remote) }
                                DispatchQueue.main.async {
                                    self.setBusy(false)
                                    self.refreshContext()
                                    if case .failure(let error) = result { self.presentError(error) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        creating = busy
        input.editor.isEditable = !busy && !running && inspection == nil
        chooseButton.isEnabled = false
        createButton.isEnabled = false
        if busy { footer.stringValue = "Updating project context…" }
        updateActions()
    }

    private func presentError(_ error: Error) {
        guard let workspace else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: workspace)
    }

    private func dismiss() {
        guard workspace?.attachedSheet == nil, modalDepth == 0 else { return }
        workspace?.orderOut(nil)
        updateElapsedTimer()
        if let previousApp, !previousApp.isTerminated {
            previousApp.activate()
        }
        previousApp = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.workspace, !window.isKeyWindow,
                  window.attachedSheet == nil, self.modalDepth == 0, !self.creating else { return }
            window.orderOut(nil)
            self.updateElapsedTimer()
        }
    }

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
            .credits: NSAttributedString(string: "Git: \(revision)\nBuilt: \(time)\nLocal clipboard-to-shell utility")
        ])
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if running || creating || rawCopyInProgress {
            if let workspace, workspace.isVisible { NSSound.beep() }
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        elapsedTimer?.invalidate()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }
}

let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
