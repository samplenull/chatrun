import AppKit
import Carbon
import ChatRunCore
import UserNotifications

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

private final class Pane: NSViewController {
    private let scroll = NSTextView.scrollableTextView()
    private var diagnosticGutter: DiagnosticGutter?
    #if !BASELINE_WORKSPACE
    weak var motion: MotionLab?
    var publishing = false
    #endif
    var streaming = false
    private var followingTail = true
    private var updatingDisplay = false
    private var observedOriginY: CGFloat = 0
    let headerActions = NSStackView()
    let headingGroup = NSStackView()
    let leadingGroup = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "Output will appear here")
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
        let root = WorkspaceSurface(role: .pane)
        #if !BASELINE_WORKSPACE
        root.trailingPane = !editable
        #endif
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.setContentHuggingPriority(.required, for: .horizontal)
        let glyph = NSImageView()
        glyph.image = WorkspaceAppearance.symbol(editable ? "terminal" : "text.alignleft", size: 13)
        glyph.contentTintColor = .secondaryLabelColor
        glyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: 16),
            glyph.heightAnchor.constraint(equalToConstant: 16)
        ])
        headingGroup.orientation = .horizontal
        headingGroup.alignment = .centerY
        headingGroup.spacing = 7
        headingGroup.addArrangedSubview(glyph)
        headingGroup.addArrangedSubview(title)
        headingGroup.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerActions.orientation = .horizontal
        headerActions.alignment = .centerY
        headerActions.spacing = 8
        leadingGroup.orientation = .horizontal
        leadingGroup.alignment = .centerY
        leadingGroup.spacing = 6
        leadingGroup.addArrangedSubview(headingGroup)
        let header = NSStackView(views: [leadingGroup, spacer, headerActions])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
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
        editor.textContainerInset = NSSize(width: 14, height: 14)
        if !editable {
            // The visible-row diagnostic gutter uses TextKit 1 geometry.
            _ = editor.layoutManager
        }
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.drawsBackground = true
        editor.backgroundColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            #if !BASELINE_WORKSPACE
            if dark { return NSColor(srgbRed: 0.063, green: 0.094, blue: 0.129, alpha: 1) }
            #endif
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
        // The border and editor surface are opaque; only the outer window uses material.
        for child in [header as NSView, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(divider)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 1),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 13),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -13),
            header.heightAnchor.constraint(equalToConstant: 43),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 1),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -1),
            divider.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -1)
        ])
        if !editable {
            emptyLabel.font = .systemFont(ofSize: 13)
            emptyLabel.textColor = .tertiaryLabelColor
            emptyLabel.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(emptyLabel)
            NSLayoutConstraint.activate([
                emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
                emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
            ])
        }
        view = root
        if !editable {
            diagnosticGutter = DiagnosticGutter(editor: editor, scroll: scroll)
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            observedOriginY = clip.bounds.origin.y
            NotificationCenter.default.addObserver(self, selector: #selector(outputBoundsChanged(_:)),
                name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func outputBoundsChanged(_ notification: Notification) {
        diagnosticGutter?.needsDisplay = true
        let clip = scroll.contentView
        let y = clip.bounds.origin.y
        guard y != observedOriginY else { return }
        observedOriginY = y
        guard !updatingDisplay else { return }
        // Track scroll movement, not the increasing height of the log.
        followingTail = clip.documentRect.maxY - clip.bounds.maxY <= 4
    }

    func resetTailFollow() {
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        observedOriginY = scroll.contentView.bounds.origin.y
        followingTail = true
    }

    func display(_ value: NSAttributedString, duringRun: Bool = false) {
        emptyLabel.isHidden = value.length != 0
        guard let storage = editor.textStorage else { return }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let selection = editor.selectedRange()
        let oldLength = storage.length
        let following = selection.length == 0 && ((streaming || duringRun)
            ? followingTail : (oldLength == 0 || clip.documentRect.maxY - clip.bounds.maxY < 28))
        updatingDisplay = true
        defer {
            observedOriginY = clip.bounds.origin.y
            updatingDisplay = false
            diagnosticGutter?.needsDisplay = true
        }
        if oldLength <= value.length,
           storage.string == (value.string as NSString).substring(to: oldLength),
           storage.isEqual(to: value.attributedSubstring(from: NSRange(location: 0, length: oldLength))) {
            if value.length > oldLength {
                storage.append(value.attributedSubstring(from: NSRange(location: oldLength, length: value.length - oldLength)))
            }
        } else if oldLength <= value.length,
                  storage.string == (value.string as NSString).substring(to: oldLength),
                  oldLength > 0 {
            // Completing a previously partial line may change its highlighting.
            // Preserve the preceding layout instead of replacing the whole log.
            let old = storage.string as NSString
            let tail = old.lineRange(for: NSRange(location: oldLength - 1, length: 0))
            let prefix = NSRange(location: 0, length: tail.location)
            if storage.attributedSubstring(from: prefix).isEqual(to: value.attributedSubstring(from: prefix)) {
                storage.replaceCharacters(in: tail, with: value.attributedSubstring(
                    from: NSRange(location: tail.location, length: value.length - tail.location)))
            } else {
                storage.setAttributedString(value)
            }
        } else {
            storage.setAttributedString(value)
        }
        editor.setSelectedRange(NSRange(location: min(selection.location, storage.length),
                                       length: min(selection.length, max(0, storage.length - min(selection.location, storage.length)))))
        if following {
            // Reveal the last insertion position before pinning the viewport to the
            // actual document bottom, including its text container inset.
            editor.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
            var bounds = clip.bounds
            bounds.origin.y = clip.documentRect.maxY - bounds.height
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        } else {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
        #if !BASELINE_WORKSPACE
        if publishing && following && value.length != 0 {
            motion?.landed(delta: clip.bounds.origin.y - origin.y)
        }
        #endif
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

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, UNUserNotificationCenterDelegate {
    private let hotKey = HotKey()
    private var shortcut: Shortcut?
    private var statusItem: NSStatusItem!
    private var statusMenu = NSMenu()
    private var workspace: WorkspaceWindow?
    private var previousApp: NSRunningApplication?
    private let input = Pane("Input", detail: "", editable: true)
    private let output = Pane("Output", detail: "", editable: false)
    private let runButton = NSButton(title: "Run", target: nil, action: nil)
    private let editSavedButton = NSButton(title: "Edit & Run", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy & Close", target: nil, action: nil)
    private let stopButton = NSButton(title: "Stop", target: nil, action: nil)
    private let captureButton = NSButton(title: "", target: nil, action: nil)
    private let rawButton = NSButton(title: "Raw", target: nil, action: nil)
    private let logButton = NSButton(title: "Log", target: nil, action: nil)
    private let statusSurface = WorkspaceSurface(role: .status)
    private let statusGlyph = NSImageView()
    private let lastRunLabel = NSTextField(labelWithString: "")
    private let contextGlyph = NSImageView()
    private let projectLabel = NSTextField(labelWithString: "")
    private let branchGlyph = NSImageView()
    private let branchLabel = NSTextField(labelWithString: "")
    private let historyButton = NSButton(title: "History", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "Ready")
    private let outputMode = OutputTabs(frame: .zero)
    private var compactTask: Task<Void, Never>?
    private var compactOutput: CompactOutput?
    private var compactAutoPending = false
    private var showingCompact: Bool { outputMode.selectedSegment == 1 }
    private let spinner = NSProgressIndicator()
    private var runStore: RunStore?
    private var runner: ShellRunner?
    private var runStoreError: String?
    private var records: [RunRecord] = []
    private var running = false {
        didSet { if oldValue != running { updateMenuBarRunState() } }
    }
    private var notificationCenter: UNUserNotificationCenter?
    private var requestingNotificationPermission = false
    private var pendingCompletionNotificationID: String?
    private var completionNotificationsEnabled: Bool {
        UserDefaults.standard.bool(forKey: "completionNotifications")
    }
    private var stopRequested = false
    private var activeRecord: RunRecord?
    private var currentRecord: RunRecord?
    private var currentData = Data()
    private var currentTruncated = false
    private var inspection: RunRecord?
    private var inspectionData = Data()
    private var inspectionTruncated = false
    private var savedDraft: String?
    private var replayTarget: Target?
    private var elapsedTimer: Timer?
    private var completionFocus = false
    private var launchTime: Date?
    private var modalDepth = 0
    private var rawCopyInProgress = false
    private var historyHint: String?
    private let footer = NSTextField(labelWithString: "Capture a shell snippet to begin.")
    private let chooseButton = NSButton(title: "Choose Folder…", target: nil, action: nil)
    private let createButton = NSButton(title: "Configure Worktree…", target: nil, action: nil)
    private let contextQueue = DispatchQueue(label: "chatrun.context", qos: .userInitiated)
    private var projects: [String: Project] = [:]
    private var registryError: String?
    private var chosen: String?
    private var target: Target?
    private var worktreePlan: Context.WorktreePlan?
    private var lastHeaders: Headers?
    private var contextPreview: InputContextPreview?
    private var scriptSyntaxError: String?
    private var syntaxDiagnostic: ShellSyntaxDiagnostic?
    private var pending: DispatchWorkItem?
    private var revision = 0
    private var creating = false
    private var appearance: Appearance = .system
    private var typography = WorkspaceTypography()
    private lazy var installedFaces = WorkspaceTypography.installedFaces()
    private var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appTitle, isDirectory: true)
    }
    private var store: ProjectStore { ProjectStore(directory: supportDirectory) }
    private var captured = false
    private var clipboardError: String?
    private var keyMonitor: Any?
    #if !BASELINE_WORKSPACE
    private var motion: MotionLab?
    #endif
    private var isDev: Bool { Bundle.main.bundleIdentifier == "com.samplenull.chatrun.dev" }
    private var appTitle: String { isDev ? "ChatRun Dev" : "ChatRun" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installEditingMenu()
        appearance = Appearance(rawValue: UserDefaults.standard.integer(forKey: "appearance")) ?? .system
        NSApp.appearance = appearance.value
        typography = WorkspaceTypography()
        do { projects = try store.load() } catch { registryError = error.localizedDescription }
        let directory = supportDirectory
        contextQueue.async { [self] in
            let result = Result { () -> (RunStore, [RunRecord]) in
                let store = try RunStore(directory: directory)
                return (store, store.history())
            }
            DispatchQueue.main.async { [self] in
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
        updateMenuBarRunState()
        // UserNotifications requires a bundled application; keep swift run usable.
        if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            notificationCenter = center
        }
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked(_:))
        _ = statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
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
            if event.keyCode == UInt16(kVK_Tab), mods == [.control],
               self.outputMode.switchToOtherTab() {
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                if mods == [.command, .shift] {
                    self.copyAndClose(nil)
                    return nil
                }
                if mods == [.command] {
                    self.runCommand(nil)
                    return nil
                }
                if mods.isEmpty, self.copyButton.isEnabled,
                    window.firstResponder === self.copyButton
                        || (self.completionFocus && window.firstResponder !== self.input.editor)
                {
                    self.copyAndClose(nil)
                    return nil
                }
            }
            return event
        }
        rebuildMenu()
        if result != noErr {
            reportHotKeyFailure(preferred, status: result)
        }
    }

    // Native responder-chain shortcuts for the programmatic accessory app.
    private func installEditingMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(title: appTitle, action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: appTitle)
        let quitItem = NSMenuItem(title: "Quit " + appTitle, action: #selector(quit(_:)), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Undo", "undo:", "z"),
            ("Redo", "redo:", "z"),
            ("Cut", "cut:", "x"),
            ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"),
            ("Select All", "selectAll:", "a")
        ] {
            let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
            item.target = nil
            item.keyEquivalentModifierMask = title == "Redo" ? [.command, .shift] : [.command]
            if title == "Cut" || title == "Select All" { edit.addItem(.separator()) }
            edit.addItem(item)
        }
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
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
        if !projects.isEmpty {
            #if !BASELINE_WORKSPACE
            menu.addItem(.separator())
            #endif
            let manage = NSMenuItem(title: "Registered Projects", action: nil, keyEquivalent: "")
            let aliases = NSMenu()
            for project in projects.values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                let key = Context.alias(project.name)
                let settings = item("Configure " + project.name + "…", #selector(configureProject(_:)))
                settings.representedObject = key
                settings.toolTip = project.root
                aliases.addItem(settings)
                let forget = item("Forget " + project.name + "…", #selector(forgetProject(_:)))
                forget.representedObject = key
                aliases.addItem(forget)
            }
            manage.submenu = aliases
            menu.addItem(manage)
        }
        #if !BASELINE_WORKSPACE
        menu.addItem(.separator())
        #endif
        let notifications = item("Completion Notifications", #selector(toggleCompletionNotifications(_:)))
        notifications.state = completionNotificationsEnabled ? .on : .off
        notifications.isEnabled = notificationCenter != nil && !requestingNotificationPermission
        notifications.toolTip = "Notify when a command completes while the workspace is inactive."
        menu.addItem(notifications)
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
        let fontItem = NSMenuItem(title: "Typography", action: nil, keyEquivalent: "")
        let typographyMenu = NSMenu()
        let preset = item("Victor Mono · 18 pt · 115%", #selector(useVictorPreset(_:)))
        preset.isEnabled = WorkspaceTypography.victorPreset(in: installedFaces) != nil
        typographyMenu.addItem(preset)
        typographyMenu.addItem(item("Reset Typography", #selector(resetTypography(_:))))
        typographyMenu.addItem(.separator())

        let familyItem = NSMenuItem(title: "Font Family & Style", action: nil, keyEquivalent: "")
        let families = NSMenu()
        let systemFont = item("System Monospaced", #selector(changeFontFace(_:)))
        systemFont.representedObject = WorkspaceTypography.system
        systemFont.state = typography.face.isEmpty ? .on : .off
        families.addItem(systemFont)
        let grouped = Dictionary(grouping: installedFaces, by: \.family)
        for family in grouped.keys.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let familyChoice = NSMenuItem(title: family, action: nil, keyEquivalent: "")
            let styles = NSMenu()
            for face in grouped[family] ?? [] {
                let option = item(face.style, #selector(changeFontFace(_:)))
                option.representedObject = face.name
                option.state = typography.face == face.name ? .on : .off
                styles.addItem(option)
            }
            familyChoice.submenu = styles
            familyChoice.state = grouped[family]?.contains(where: { $0.name == typography.face }) == true ? .on : .off
            families.addItem(familyChoice)
        }
        familyItem.submenu = families
        typographyMenu.addItem(familyItem)

        let sizeItem = NSMenuItem(title: "Font Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for size in WorkspaceTypography.sizes {
            let option = item("\(size) pt", #selector(changeFontSize(_:)))
            option.tag = size
            option.state = typography.size == size ? .on : .off
            sizes.addItem(option)
        }
        sizeItem.submenu = sizes
        typographyMenu.addItem(sizeItem)

        let spacingItem = NSMenuItem(title: "Line Height", action: nil, keyEquivalent: "")
        let spacings = NSMenu()
        for spacing in WorkspaceTypography.spacings {
            let option = item("\(spacing)%", #selector(changeLineSpacing(_:)))
            option.tag = spacing
            option.state = typography.spacing == spacing ? .on : .off
            spacings.addItem(option)
        }
        spacingItem.submenu = spacings
        typographyMenu.addItem(spacingItem)

        let trackingItem = NSMenuItem(title: "Character Spacing", action: nil, keyEquivalent: "")
        let tracking = NSMenu()
        for (index, value) in WorkspaceTypography.trackingValues.enumerated() {
            let option = item(value == 0 ? "Default" : "+\(value) pt", #selector(changeTracking(_:)))
            option.tag = index
            option.state = typography.tracking == value ? .on : .off
            tracking.addItem(option)
        }
        trackingItem.submenu = tracking
        typographyMenu.addItem(trackingItem)

        let ligatures = item("Use Ligatures", #selector(toggleLigatures(_:)))
        ligatures.state = typography.ligatures ? .on : .off
        typographyMenu.addItem(ligatures)
        fontItem.submenu = typographyMenu
        menu.addItem(fontItem)
        #if !BASELINE_WORKSPACE
        if let motion {
            let effects = NSMenuItem(title: "Effects", action: nil, keyEquivalent: "")
            effects.submenu = motion.menu(sampleAllowed: isDev && !running && !creating &&
                inspection == nil && !rawCopyInProgress && input.editor.string.isEmpty)
            menu.addItem(effects)
        } else {
            menu.addItem(item("Effects…", #selector(showMotionSettings(_:))))
        }
        #endif
        if shortcut == nil {
            let message = NSMenuItem(title: "Shortcut unavailable", action: nil, keyEquivalent: "")
            message.isEnabled = false
            menu.addItem(message)
        }
        menu.addItem(.separator())
        menu.addItem(item("About \(appTitle)", #selector(showAbout(_:))))
        menu.addItem(item("Quit \(appTitle)", #selector(quit(_:)), key: "q"))
        statusMenu = menu
    }

    private func updateMenuBarRunState() {
        guard let button = statusItem?.button else { return }
        button.image = StatusGlyph.image(dev: isDev, running: running)
        let title = appTitle + (running ? " · Running" : "")
        button.toolTip = title + " · Click to show workspace; right-click for menu"
        button.setAccessibilityLabel(title)
    }

    @objc private func toggleCompletionNotifications(_ sender: NSMenuItem) {
        guard let center = notificationCenter, !requestingNotificationPermission else { return }
        if completionNotificationsEnabled {
            UserDefaults.standard.set(false, forKey: "completionNotifications")
            if let id = pendingCompletionNotificationID {
                acknowledgeCompletionNotification(id: id)
            }
            rebuildMenu()
            return
        }
        requestingNotificationPermission = true
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.requestingNotificationPermission = false
                UserDefaults.standard.set(granted, forKey: "completionNotifications")
                self.rebuildMenu()
                if !granted {
                    self.showWorkspace()
                    self.presentError(ContextError(error?.localizedDescription ??
                        "Notifications are not allowed. Enable \(self.appTitle) in System Settings → Notifications, then try again."))
                }
            }
        }
    }

    private var workspaceIsActive: Bool {
        NSApp.isActive && workspace?.isVisible == true &&
            (workspace?.isKeyWindow == true || workspace?.attachedSheet?.isKeyWindow == true)
    }

    private func notifyCompletion(status: RunRecord.Status, duration: TimeInterval?,
                                  exitCode: Int32?, id: UUID) {
        guard let center = notificationCenter,
              let notice = CompletionNotice.make(status: status, duration: duration, exitCode: exitCode,
                  enabled: completionNotificationsEnabled, workspaceActive: workspaceIsActive)
        else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        if status != .succeeded { content.sound = .default }
        // Do not expose commands, paths, or output in Notification Center.
        let identifier = id.uuidString
        pendingCompletionNotificationID = identifier
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { [weak self] error in
            if let error { NSLog("ChatRun completion notification failed: %@", error.localizedDescription) }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.pendingCompletionNotificationID != identifier {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                    center.removeDeliveredNotifications(withIdentifiers: [identifier])
                }
            }
        }
    }

    private func acknowledgeCompletionNotification(id: String) {
        if pendingCompletionNotificationID == id { pendingCompletionNotificationID = nil }
        notificationCenter?.removePendingNotificationRequests(withIdentifiers: [id])
        notificationCenter?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.completionNotificationsEnabled, !self.workspaceIsActive,
                  self.pendingCompletionNotificationID == notification.request.identifier else {
                completionHandler([]); return
            }
            completionHandler([.banner, .list, .sound])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                self?.showWorkspace()
            }
            completionHandler()
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            rebuildMenu()
            let menu = statusMenu
            modalDepth += 1
            sender.highlight(true)
            defer {
                sender.highlight(false)
                modalDepth -= 1
                hideAfterFocusLoss()
            }
            let anchor = NSPoint(x: sender.bounds.minX,
                                 y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
            menu.popUp(positioning: nil, at: anchor, in: sender)
        } else {
            showWorkspace()
        }
    }

    @objc private func changeFontSize(_ sender: NSMenuItem) {
        guard WorkspaceTypography.sizes.contains(sender.tag) else { return }
        typography.size = sender.tag
        typographyChanged()
    }

    @objc private func changeFontFace(_ sender: NSMenuItem) {
        guard let face = sender.representedObject as? String,
              face.isEmpty || installedFaces.contains(where: { $0.name == face }) else { return }
        typography.face = face
        typographyChanged()
    }

    @objc private func changeLineSpacing(_ sender: NSMenuItem) {
        guard WorkspaceTypography.spacings.contains(sender.tag) else { return }
        typography.spacing = sender.tag
        typographyChanged()
    }

    @objc private func changeTracking(_ sender: NSMenuItem) {
        guard WorkspaceTypography.trackingValues.indices.contains(sender.tag) else { return }
        typography.tracking = WorkspaceTypography.trackingValues[sender.tag]
        typographyChanged()
    }

    @objc private func toggleLigatures(_ sender: NSMenuItem) {
        typography.ligatures.toggle()
        typographyChanged()
    }

    @objc private func useVictorPreset(_ sender: NSMenuItem) {
        guard let face = WorkspaceTypography.victorPreset(in: installedFaces) else { return }
        typography.face = face.name
        typography.size = 18
        typography.spacing = 115
        typography.tracking = 0
        typography.ligatures = true
        typographyChanged()
    }

    @objc private func resetTypography(_ sender: NSMenuItem) {
        typography.face = WorkspaceTypography.system
        typography.size = 15
        typography.spacing = 100
        typography.tracking = 0
        typography.ligatures = false
        typographyChanged()
    }

    private func typographyChanged() {
        typography.save()
        if workspace != nil { applyFontSize() }
        rebuildMenu()
    }

    private func applyFontSize() {
        typography.apply(to: input.editor)
        // The output renderer applies per-span font traits; don't overwrite them here.
        output.editor.font = typography.font
        output.editor.defaultParagraphStyle = typography.paragraph
        if captured { highlightScript(input.editor.string) }
        if workspace != nil { renderCurrentOutput() }
    }

    @objc private func changeAppearance(_ sender: NSMenuItem) {
        guard let choice = Appearance(rawValue: sender.tag) else { return }
        appearance = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "appearance")
        NSApp.appearance = choice.value
        if captured { highlightScript(input.editor.string) }
        if workspace != nil { renderCurrentOutput() }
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
        modalDepth += 1
        defer { modalDepth -= 1 }
        let alert = NSAlert()
        alert.messageText = "Could not register \(choice.title)"
        alert.informativeText = "macOS returned \(status). The shortcut may already be in use. Choose another in the menu bar. Clipboard capture is still available there."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func makeWindow() -> WorkspaceWindow {
        let window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 550),
                                     styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        window.title = appTitle
        window.minSize = NSSize(width: 800, height: 380)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.onDismiss = { [weak self] in self?.dismiss() }
        window.animationBehavior = .utilityWindow
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = "WorkspaceSplit"
        for pane in [input, output] {
            let item = NSSplitViewItem(viewController: pane)
            item.minimumThickness = pane === output ? 370 : 300
            item.canCollapse = false
            split.addSplitViewItem(item)
        }
        // Load the pane hierarchies before configuring their arranged subviews.
        _ = input.view
        _ = output.view
        configureExecutionControls()
        input.headerActions.addArrangedSubview(captureButton)
        input.headerActions.addArrangedSubview(historyButton)
        input.headerActions.setCustomSpacing(16, after: captureButton)
        output.leadingGroup.addArrangedSubview(outputMode)
        output.headerActions.addArrangedSubview(statusSurface)
        let header = makeWorkspaceHeader()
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
        footer.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        for label in [projectLabel, branchLabel] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.isHidden = true
            label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        }
        projectLabel.textColor = .labelColor
        projectLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        branchLabel.textColor = .systemBlue
        branchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        branchGlyph.image = WorkspaceAppearance.symbol("arrow.triangle.branch", size: 12)
        branchGlyph.contentTintColor = .systemBlue
        branchGlyph.isHidden = true
        branchGlyph.translatesAutoresizingMaskIntoConstraints = false
        branchGlyph.widthAnchor.constraint(equalToConstant: 15).isActive = true
        branchGlyph.heightAnchor.constraint(equalToConstant: 15).isActive = true
        background.addSubview(splitContent)
        header.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(header)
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
        createButton.title = ""
        createButton.image = WorkspaceAppearance.symbol("slider.horizontal.3", size: 13)
        createButton.imagePosition = .imageOnly
        createButton.toolTip = "Configure Worktree…"
        createButton.setAccessibilityLabel("Configure Worktree")
        contextGlyph.image = WorkspaceAppearance.symbol("folder", size: 12)
        contextGlyph.contentTintColor = .secondaryLabelColor
        contextGlyph.translatesAutoresizingMaskIntoConstraints = false
        contextGlyph.widthAnchor.constraint(equalToConstant: 15).isActive = true
        contextGlyph.heightAnchor.constraint(equalToConstant: 15).isActive = true
        footer.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        lastRunLabel.font = .systemFont(ofSize: 11)
        lastRunLabel.textColor = .tertiaryLabelColor
        lastRunLabel.lineBreakMode = .byTruncatingTail
        lastRunLabel.setContentCompressionResistancePriority(.init(rawValue: 240), for: .horizontal)
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [contextGlyph, projectLabel, branchGlyph, branchLabel, space,
                                      footer, chooseButton, createButton, lastRunLabel])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 9
        bar.setCustomSpacing(4, after: contextGlyph)
        bar.setCustomSpacing(4, after: branchGlyph)
        bar.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(bar)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: background.topAnchor, constant: 7),
            header.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 84),
            header.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            header.heightAnchor.constraint(equalToConstant: 38),
            splitContent.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 9),
            splitContent.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            splitContent.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            splitContent.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -10),
            bar.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -12),
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            lastRunLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 290)
        ])
        window.contentViewController = controller
        window.setFrameAutosaveName("WorkspaceWindow")
        // Old persisted frames may be narrower than the new content minimum.
        if window.frame.width < window.minSize.width || window.frame.height < window.minSize.height {
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: max(window.frame.width, window.minSize.width), height: max(window.frame.height, window.minSize.height))), display: false)
        }
        #if !BASELINE_WORKSPACE
        let lab = MotionLab(input: input.editor, output: output.editor, status: statusSurface,
                            outcomeSurface: output.view as! WorkspaceSurface)
        motion = lab
        output.motion = lab
        lab.observe(window)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionPreferenceChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        lab.onSample = { [weak self] in self?.loadSample() }
        lastRunLabel.textColor = .secondaryLabelColor
        #endif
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
        if completionFocus && copyButton.isEnabled { focusCopyAction() }
        else if !running { window.makeFirstResponder(input.editor) }
        renderCurrentOutput()
        updateElapsedTimer()
    }

    private func updatePasteAvailability() {
        captureButton.isHidden = running
        captureButton.isEnabled = !running && !creating && !rawCopyInProgress
    }

    @objc private func capture(_ sender: Any?) {
        if creating || running || rawCopyInProgress || modalDepth > 0 || workspace?.attachedSheet != nil {
            showWorkspace()
            return
        }
        let snapshot = NSPasteboard.general.string(forType: .string)
        if (sender as? NSButton) === captureButton,
            snapshot?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        {
            NSSound.beep()
            return
        }
        populate(snapshot)
    }

    #if !BASELINE_WORKSPACE
    private func loadSample() {
        guard !running, !creating, inspection == nil, !rawCopyInProgress, input.editor.string.isEmpty else { return }
        populate(MotionLab.sample)
    }

    @objc private func showMotionSettings(_ sender: NSMenuItem) {
        showWorkspace()
        guard let menu = motion?.menu(sampleAllowed: isDev && !running && !creating &&
            inspection == nil && !rawCopyInProgress && input.editor.string.isEmpty),
            let button = statusItem.button
        else { return }
        modalDepth += 1
        defer {
            modalDepth -= 1
            hideAfterFocusLoss()
        }
        let anchor = NSPoint(x: button.bounds.minX,
                             y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
        menu.popUp(positioning: nil, at: anchor, in: button)
    }

    @objc private func motionPreferenceChanged() {
        updateStatus()
        updateElapsedTimer()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateElapsedTimer() }
    #endif

    private func populate(_ snapshot: String?) {
        showWorkspace()
        clipboardError = snapshot == nil ? "Clipboard has no readable text." : nil
        input.editor.string = snapshot ?? ""
        typography.apply(to: input.editor)
        input.editor.undoManager?.removeAllActions()
        input.editor.setSelectedRange(NSRange(location: 0, length: 0))
        input.editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        inspection = nil
        savedDraft = nil
        clearResult()
        input.editor.isEditable = true
        rebuildHistory()
        captured = true
        chosen = nil
        replayTarget = nil
        lastHeaders = nil
        refreshContext()
        workspace?.makeFirstResponder(input.editor)
    }

    @objc private func resume(_ sender: Any?) { showWorkspace() }

    func textDidChange(_ notification: Notification) {
        guard !running, !creating, inspection == nil else { return }
        if currentRecord != nil { clearResult() }
        completionFocus = false
        clipboardError = nil
        captured = true
        refreshContext(editing: true)
    }

    // Keep identity separate from transient validation and preparation messages.
    // The full canonical path remains visible on hover, including before Run.
    private func setFooter(project: String? = nil, target: Target? = nil,
                           message: String? = nil, color: NSColor = .secondaryLabelColor,
                           detail: String? = nil) {
        let name = project ?? target.map {
            let path = ($0.path as NSString).abbreviatingWithTildeInPath
            return path == "~" ? "Home" : path
        }
        projectLabel.stringValue = name ?? ""
        projectLabel.isHidden = name == nil
        branchLabel.stringValue = target?.branch ?? ""
        branchLabel.isHidden = target?.branch == nil
        branchGlyph.isHidden = branchLabel.isHidden
        footer.stringValue = message ?? ""
        footer.textColor = color
        footer.isHidden = message == nil || message == ""
        let tooltip = [project.map { "Project: \($0)" }, target.flatMap(\.branch).map { "Branch: \($0)" },
                       target.map { "Path: \($0.path)" }, detail ?? message]
            .compactMap { $0 }.joined(separator: "\n")
        for view in [contextGlyph, projectLabel, branchGlyph, branchLabel, footer] as [NSView] {
            view.toolTip = tooltip.isEmpty ? nil : tooltip
        }
    }

    private func setPlannedFooter(project: String?, plan: Context.WorktreePlan, warning: String? = nil) {
        let message: String
        switch plan.source {
        case .fetch: message = "Fetch & create on Run"
        case .base: message = "New branch & worktree on Run"
        case .local, .tracking: message = "Create worktree on Run"
        }
        setFooter(project: project, target: plan.target,
                  message: [warning, message].compactMap { $0 }.joined(separator: "  ·  "),
                  color: .systemOrange,
                  detail: [warning, plan.summary + " on Run"].compactMap { $0 }.joined(separator: "\n"))
    }

    private func refreshContext(editing: Bool = false) {
        pending?.cancel()
        revision += 1
        let token = revision
        guard captured, !creating, !running, inspection == nil else {
            invalidateContextPreview()
            return
        }
        let script = input.editor.string
        syntaxDiagnostic = nil
        highlightScript(script)
        if let clipboardError {
            invalidateContextPreview()
            setFooter(message: clipboardError)
            return
        }
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            invalidateContextPreview()
            setFooter(message: "Input is empty.")
            return
        }
        guard script.utf8.count <= 60 * 1024, !script.contains("\0") else {
            invalidateContextPreview()
            setFooter(message: "Input exceeds 60 KiB or contains a NUL byte.", color: .systemOrange)
            return
        }
        do {
            let headers = try Headers.parse(script)
            if headers.project != nil, let registryError {
                invalidateContextPreview()
                setFooter(message: "Project registry unavailable: " + registryError, color: .systemRed)
                return
            }

            // Body edits reuse the resolved directory, branch and explicit worktree
            // plan. Run still revalidates both the actual context and shell script.
            if let cached = contextPreview, cached.isReusable(for: headers, editing: editing) {
                historyHint = nil
                // Keep the last syntax error visible and Run disabled until the
                // new check succeeds. Otherwise keep Run available while editing.
                // ShellRunner always validates the current script before execution.
                updateActions()
                let work = DispatchWorkItem { [weak self] in
                    let syntaxError = Context.syntaxDiagnostic(script)
                    DispatchQueue.main.async {
                        guard let self, self.revision == token, !self.creating,
                              !self.running, self.inspection == nil else { return }
                        self.applyContextPreview(cached, syntaxError: syntaxError, script: script)
                    }
                }
                pending = work
                contextQueue.asyncAfter(deadline: .now() + 0.5, execute: work)
                return
            }

            invalidateContextPreview()
            if lastHeaders != headers { chosen = nil; replayTarget = nil }
            lastHeaders = headers
            let entry = headers.project.flatMap { projects[Context.alias($0)] }
            chooseButton.title = headers.project == nil ? "Choose Folder…" : (entry == nil ? "Register Project…" : "Choose Worktree…")
            chooseButton.isEnabled = headers.cwd == nil
            chooseButton.isHidden = headers.cwd != nil
            setFooter(project: headers.project, message: "Resolving context…")
            let registry = projects
            let selected = chosen
            let savedTarget = replayTarget
            let work = DispatchWorkItem { [weak self] in
                let resolution = Context.preview(headers, projects: registry, chosen: selected, savedTarget: savedTarget)
                let syntaxError = Context.syntaxDiagnostic(script)
                let canPrepare = savedTarget == nil && entry?.common != nil && headers.branch != nil
                let preview = InputContextPreview(headers: headers, resolution: resolution, canPrepare: canPrepare)
                DispatchQueue.main.async {
                    guard let self, self.revision == token, !self.creating,
                          !self.running, self.inspection == nil else { return }
                    self.applyContextPreview(preview, syntaxError: syntaxError, script: script)
                }
            }
            pending = work
            contextQueue.asyncAfter(deadline: .now() + (editing ? 0.5 : 0.18), execute: work)
        } catch {
            invalidateContextPreview()
            setFooter(message: error.localizedDescription, color: .systemRed)
        }
    }

    private func invalidateContextPreview() {
        contextPreview = nil
        scriptSyntaxError = nil
        syntaxDiagnostic = nil
        underlineSyntaxError(in: input.editor.string)
        target = nil
        worktreePlan = nil
        historyHint = nil
        chooseButton.isEnabled = false
        createButton.isEnabled = false
        updateActions()
    }

    private func applyContextPreview(_ preview: InputContextPreview, syntaxError diagnostic: ShellSyntaxDiagnostic?, script: String) {
        contextPreview = preview
        syntaxDiagnostic = diagnostic
        let syntaxError = diagnostic?.message
        scriptSyntaxError = syntaxError
        underlineSyntaxError(in: script)
        let headers = preview.headers
        historyHint = nil
        switch preview.resolution {
        case .resolved(let resolved, let plan):
            target = resolved
            worktreePlan = plan
            createButton.isEnabled = plan != nil && syntaxError == nil
            if headers.project != nil { chooseButton.isEnabled = false }
            if let syntaxError {
                setFooter(project: headers.project, target: resolved, message: syntaxError, color: .systemRed)
            } else {
                let fingerprint = RunRecord.fingerprint(script: script, target: resolved)
                if let previous = records.first(where: { !$0.status.active && $0.fingerprint == fingerprint }) {
                    historyHint = lastRunDescription(previous)
                }
                let warning = Context.formatWarning(script)
                if let plan {
                    setPlannedFooter(project: headers.project, plan: plan, warning: warning)
                } else {
                    setFooter(project: headers.project, target: resolved, message: warning,
                              color: warning == nil ? .secondaryLabelColor : .systemOrange)
                }
            }
        case .failed(let message):
            target = nil
            worktreePlan = nil
            let messages = [Context.formatWarning(script), message, syntaxError].compactMap { $0 }
            createButton.isEnabled = syntaxError == nil && preview.canPrepare
            setFooter(project: headers.project, message: messages.joined(separator: "  ·  "), color: .systemOrange)
        }
        updateActions()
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
        underlineSyntaxError(in: script)
    }

    private func underlineSyntaxError(in script: String) {
        guard let layout = input.editor.layoutManager else { return }
        let whole = NSRange(location: 0, length: (script as NSString).length)
        guard whole.length > 0 else { return }
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: whole)
        layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: whole)
        guard let range = syntaxDiagnostic?.lineRange(in: script) else { return }
        layout.addTemporaryAttributes([
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: NSColor.systemRed
        ], forCharacterRange: range)
    }

    @objc private func chooseFolder(_ sender: Any?) {
        guard !creating, !running, inspection == nil, let headers = try? Headers.parse(input.editor.string), headers.cwd == nil, let window = workspace else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let existing = headers.project.flatMap { projects[Context.alias($0)] }
        if let existing { panel.directoryURL = URL(fileURLWithPath: existing.root) }
        else if headers.project == nil { panel.directoryURL = URL(fileURLWithPath: chosen ?? FileManager.default.homeDirectoryForCurrentUser.path) }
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
                        self.rebuildMenu()
                        self.chosen = directory
                        self.replayTarget = nil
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
        panel.title = "Plan Git Worktree"
        panel.prompt = "Choose Path"
        panel.canCreateDirectories = true
        let suggested = URL(fileURLWithPath: Context.defaultWorktreeDestination(project: entry, headers: headers))
        let parent = suggested.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) {
            panel.directoryURL = parent
        } else {
            panel.directoryURL = parent.deletingLastPathComponent()
        }
        panel.nameFieldStringValue = suggested.lastPathComponent
        let token = revision
        let script = input.editor.string
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path, self.revision == token else { return }
            self.setBusy(true)
            self.contextQueue.async {
                let result = Result { () -> (Context.BranchOptions, [String]) in
                    try Context.validateScript(script)
                    return (try Context.branchOptions(project: entry, branch: branch),
                            try Context.configuredRemotes(project: entry))
                }
                DispatchQueue.main.async {
                    switch result {
                    case .failure(let error): self.setBusy(false); self.refreshContext(); self.presentError(error)
                    case .success(let (options, remotes)):
                        let alert = NSAlert()
                        alert.messageText = "Prepare worktree on Run?"
                        alert.informativeText = "Project: \(name)\nBranch: \(branch)\nPath: \(path)\n\nNothing is created until you press Run. Choose NEW branch only when intentionally starting from a base ref."
                        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
                        var sources: [Context.WorktreePlan.Source] = []
                        func addChoice(_ title: String, source: Context.WorktreePlan.Source) {
                            sources.append(source)
                            picker.addItem(withTitle: title)
                        }
                        if options.localExists {
                            addChoice("Existing local branch", source: .local)
                        } else if let name = headers.remote {
                            if remotes.contains(name) {
                                if options.remotes.contains(name) {
                                    addChoice("Track \(name)/\(branch)", source: .tracking(name))
                                } else {
                                    addChoice("Fetch \(name)/\(branch)", source: .fetch(name))
                                }
                            }
                        } else if let name = headers.base {
                            if options.remotes.isEmpty {
                                for ref in options.bases where ref == name || ref == "refs/heads/" + name || ref == "refs/remotes/" + name {
                                    addChoice("NEW branch from \(ref)", source: .base(ref))
                                }
                            }
                        } else {
                            for remote in remotes {
                                if options.remotes.contains(remote) {
                                    addChoice("Track \(remote)/\(branch)", source: .tracking(remote))
                                } else {
                                    addChoice("Fetch \(remote)/\(branch)", source: .fetch(remote))
                                }
                            }
                            if options.remotes.isEmpty {
                                for ref in options.bases {
                                    addChoice("NEW branch from \(ref)", source: .base(ref))
                                }
                            }
                        }
                        guard !sources.isEmpty else {
                            self.setBusy(false); self.refreshContext()
                            self.presentError(ContextError("No remote or base branch is available."))
                            return
                        }
                        alert.accessoryView = picker
                        alert.addButton(withTitle: "Use Plan")
                        alert.addButton(withTitle: "Cancel")
                        alert.beginSheetModal(for: window) { response in
                            guard response == .alertFirstButtonReturn,
                                  sources.indices.contains(picker.indexOfSelectedItem) else {
                                self.setBusy(false); self.refreshContext(); return
                            }
                            let source = sources[picker.indexOfSelectedItem]
                            self.contextQueue.async {
                                let result = Result { try Context.planWorktree(project: entry, headers: headers,
                                                                                destination: path, source: source) }
                                DispatchQueue.main.async {
                                    self.setBusy(false)
                                    switch result {
                                    case .failure(let error): self.refreshContext(); self.presentError(error)
                                    case .success(let plan):
                                        self.applyContextPreview(InputContextPreview(
                                            headers: headers, resolution: .resolved(plan.target, plan), canPrepare: true),
                                            syntaxError: nil, script: script)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @objc private func configureProject(_ sender: NSMenuItem) {
        guard !running, !creating, !rawCopyInProgress, registryError == nil,
              let key = sender.representedObject as? String, let project = projects[key] else { return }
        showWorkspace()
        guard let window = workspace, window.attachedSheet == nil else { return }

        let alert = NSAlert()
        alert.messageText = "Configure \(project.name)"
        alert.informativeText = "Update the registered checkout after moving it, and optionally set a dedicated worktrees directory. No files are moved. Existing worktrees and saved runs retain their paths. Leave Worktrees directory empty for the legacy sibling layout."

        let repository = NSTextField(string: project.root)
        let worktrees = NSTextField(string: project.worktreesDirectory ?? "")
        worktrees.placeholderString = "Optional absolute path (or ~/...)"
        let fields = NSStackView(views: [
            NSTextField(labelWithString: "Repository directory"), repository,
            NSTextField(labelWithString: "Worktrees directory"), worktrees
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 7
        fields.frame = NSRect(x: 0, y: 0, width: 480, height: 110)
        for field in [repository, worktrees] {
            field.widthAnchor.constraint(equalToConstant: 480).isActive = true
        }
        alert.accessoryView = fields
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = repository
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let path = repository.stringValue
            let worktreesPath = worktrees.stringValue
            var registry = self.projects
            self.setBusy(true)
            let store = self.store
            self.contextQueue.async {
                let result = Result { () -> [String: Project] in
                    registry[key] = try Context.configureProject(project, repository: path,
                                                                 worktreesDirectory: worktreesPath)
                    try store.save(registry)
                    return registry
                }
                DispatchQueue.main.async {
                    self.setBusy(false)
                    switch result {
                    case .success(let updated):
                        self.projects = updated
                        self.chosen = nil
                        self.rebuildMenu()
                        self.refreshContext()
                    case .failure(let error):
                        self.refreshContext()
                        self.presentError(error)
                    }
                }
            }
        }
    }

    @objc private func forgetProject(_ sender: NSMenuItem) {
        guard !running, !creating, !rawCopyInProgress, registryError == nil,
              let key = sender.representedObject as? String, let project = projects[key] else { return }
        showWorkspace()
        guard let window = workspace, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Forget \(project.name)?"
        alert.informativeText = "Only the ChatRun project alias is removed. Git repositories, worktrees, files and history are unchanged."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            var updated = self.projects
            updated.removeValue(forKey: key)
            self.setBusy(true)
            self.saveRegistry(updated)
        }
    }

    private func saveRegistry(_ registry: [String: Project]) {
        let store = self.store
        contextQueue.async {
            let result = Result { try store.save(registry) }
            DispatchQueue.main.async {
                self.setBusy(false)
                switch result {
                case .success:
                    self.projects = registry
                    self.chosen = nil
                    self.rebuildMenu()
                    self.refreshContext()
                case .failure(let error):
                    self.refreshContext()
                    self.presentError(error)
                }
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        creating = busy
        input.editor.isEditable = !busy && !running && inspection == nil
        chooseButton.isEnabled = false
        createButton.isEnabled = false
        if busy { setFooter(message: "Updating project context…") }
        updateActions()
        if !busy { hideAfterFocusLoss() }
    }

    private func presentError(_ error: Error) {
        guard let workspace else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: workspace)
    }


    // MARK: - Execution controls and unified system toolbar

    private func configureExecutionControls() {
        for (button, selector, symbol, help) in [
            (runButton, #selector(runCommand(_:)), "play.fill", "Run (⌘↩)"),
            (editSavedButton, #selector(editSavedRun(_:)), "pencil", "Load saved script into editable Input"),
            (copyButton, #selector(copyAndClose(_:)), "doc.on.doc", "Copy report and close (⌘⇧↩)"),
            (stopButton, #selector(stopCommand(_:)), "stop.fill", "Stop the active process group")
        ] {
            button.target = self
            button.action = selector
            button.image = WorkspaceAppearance.symbol(symbol)
            button.toolTip = help
            WorkspaceAppearance.action(button, destructive: button === stopButton)
        }
        WorkspaceAppearance.action(captureButton)
        captureButton.title = "Paste"
        captureButton.image = WorkspaceAppearance.symbol("clipboard", size: 12)
        captureButton.imagePosition = .imageLeading
        captureButton.controlSize = .small
        captureButton.font = .systemFont(ofSize: 12, weight: .medium)
        captureButton.isBordered = false
        captureButton.contentTintColor = .secondaryLabelColor
        captureButton.toolTip = "Paste clipboard content for review; Run executes the script"
        captureButton.setAccessibilityLabel("Paste Clipboard")
        captureButton.target = self
        captureButton.action = #selector(capture(_:))

        for (button, selector, symbol, help) in [
            (rawButton, #selector(copyRawOutput(_:)), "doc.on.doc", "Copy Raw Output"),
            (logButton, #selector(revealLog(_:)), "folder", "Reveal Full Log in Finder"),
        ] {
            WorkspaceAppearance.action(button)
            button.image = WorkspaceAppearance.symbol(symbol, size: 12)
            button.imagePosition = .imageLeading
            button.controlSize = .regular
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = help
            button.setAccessibilityLabel(help)
            button.target = self
            button.action = selector
            button.isHidden = true
        }
        outputMode.configure(target: self, action: #selector(changeOutputMode(_:)))
        outputMode.setAvailability(output: false, compact: false)
        outputMode.isHidden = true
        output.headingGroup.isHidden = false
        stopButton.isHidden = true
        editSavedButton.isHidden = true
        copyButton.isHidden = true
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        statusGlyph.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalToConstant: 14),
            statusGlyph.widthAnchor.constraint(equalToConstant: 13),
            statusGlyph.heightAnchor.constraint(equalToConstant: 13)
        ])
        spinner.isHidden = true
        let statusRow = NSStackView(views: [statusGlyph, spinner, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 5
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusSurface.addSubview(statusRow)
        NSLayoutConstraint.activate([
            statusRow.leadingAnchor.constraint(equalTo: statusSurface.leadingAnchor, constant: 8),
            statusRow.trailingAnchor.constraint(equalTo: statusSurface.trailingAnchor, constant: -8),
            statusRow.topAnchor.constraint(equalTo: statusSurface.topAnchor, constant: 5),
            statusRow.bottomAnchor.constraint(equalTo: statusSurface.bottomAnchor, constant: -5)
        ])
        WorkspaceAppearance.action(historyButton)
        historyButton.controlSize = .small
        historyButton.font = .systemFont(ofSize: 11, weight: .medium)
        historyButton.image = WorkspaceAppearance.symbol("clock.arrow.circlepath", size: 12)
        historyButton.target = self
        historyButton.action = #selector(showHistory(_:))
        historyButton.setAccessibilityLabel("Run history")
        historyButton.toolTip = "Browse previous runs"
    }

    private func makeWorkspaceHeader() -> NSStackView {
        let title = NSTextField(labelWithString: "ChatRun")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        #if !BASELINE_WORKSPACE
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        #endif
        let brand = NSStackView(views: [title])
        brand.orientation = .horizontal
        brand.alignment = .centerY
        brand.spacing = 7
        if isDev {
            let tag = NSTextField(labelWithString: "DEV")
            tag.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
            tag.textColor = .systemOrange
            brand.addArrangedSubview(tag)
        }
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [
            editSavedButton, runButton, rawButton, logButton, copyButton, stopButton,
        ])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10
        actions.setCustomSpacing(6, after: rawButton)
        let header = NSStackView(views: [brand, space, actions])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        return header
    }

    private var displayedRecord: RunRecord? { inspection ?? currentRecord }
    private var canRun: Bool {
        (inspection != nil || (captured && target != nil && scriptSyntaxError == nil)) &&
            runner != nil && !running && !creating && !rawCopyInProgress
    }

    private func updateActions() {
        let warning = captured || inspection != nil ? Context.formatWarning(input.editor.string) : nil
        runButton.title = warning == nil ? (displayedRecord == nil ? "Run" : "Run Again") : "Run Anyway"
        runButton.isEnabled = canRun
        let hasResult = displayedRecord.map { !$0.status.active } ?? false
        let canCopy = hasResult && runStore != nil && !running && !creating && !rawCopyInProgress
        let compactReady = compactOutput != nil && compactOutput?.runID == displayedRecord?.id
        copyButton.title = showingCompact ? "Copy Compact & Close" : "Copy & Close"
        copyButton.toolTip =
            compactAutoPending
            ? "Preparing compact report…"
            : (showingCompact ? "Copy compact report and close (⌘⇧↩)" : "Copy report and close (⌘⇧↩)")
        copyButton.isEnabled = canCopy && !compactAutoPending && (!showingCompact || compactReady)
        historyButton.isEnabled = !running && !creating && !rawCopyInProgress && !records.isEmpty
        chooseButton.isHidden = running || creating || inspection != nil || !chooseButton.isEnabled
        createButton.isHidden = running || creating || inspection != nil || !createButton.isEnabled
        let showTabs = hasResult && compactReady && !running
        outputMode.isHidden = !showTabs
        output.headingGroup.isHidden = showTabs
        outputMode.setAvailability(output: canCopy, compact: canCopy && compactReady)
        stopButton.isHidden = !running
        stopButton.isEnabled = running && !stopRequested && activeRecord?.status != .cancelling
        updatePasteAvailability()
        rawButton.isHidden = !hasResult || running
        logButton.isHidden = !hasResult || running
        rawButton.isEnabled = canCopy
        logButton.isEnabled = canCopy
        runButton.isHidden = running
        editSavedButton.isHidden = inspection == nil || running
        editSavedButton.isEnabled = inspection != nil && !running && !creating && !rawCopyInProgress
        copyButton.isHidden = !hasResult || running
        WorkspaceAppearance.tint(runButton, primary: !hasResult)
        WorkspaceAppearance.tint(copyButton, primary: true)
        WorkspaceAppearance.tint(stopButton, destructive: true)
        let hint = inspection == nil ? (historyHint ?? currentRecord.map(lastRunDescription)) : nil
        lastRunLabel.stringValue = hint ?? ""
        lastRunLabel.toolTip = currentRecord.map { "\($0.startedAt.formatted(date: .abbreviated, time: .standard)) · \(hint ?? "")" } ?? hint
        lastRunLabel.isHidden = hint == nil || running || creating || worktreePlan != nil
        if let runStoreError, !running, captured, target != nil {
            setFooter(project: lastHeaders?.project, target: target,
                      message: "Run storage unavailable: " + runStoreError, color: .systemRed)
        }
        updateStatus()
    }

    private var replacesUnsavedDraft: Bool {
        guard inspection != nil, currentRecord == nil, let draft = savedDraft else { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != input.editor.string
    }

    // History stays immutable. Explicit replay or edit promotes the saved input,
    // with its exact target pinned until the user changes the context.
    private func adoptSavedRun(_ record: RunRecord) {
        inspection = nil
        inspectionData = Data()
        inspectionTruncated = false
        savedDraft = nil
        captured = true
        clipboardError = nil
        chosen = record.target.path
        replayTarget = record.target
        lastHeaders = try? Headers.parse(input.editor.string)
        target = record.target
        worktreePlan = nil
        input.editor.isEditable = true
        input.editor.undoManager?.removeAllActions()
        rebuildHistory()
    }

    @objc private func editSavedRun(_ sender: Any?) {
        guard let record = inspection, !running, !creating, !rawCopyInProgress,
              let window = workspace, window.attachedSheet == nil else { return }
        let token = revision
        func edit() {
            guard revision == token, inspection?.id == record.id else { return }
            adoptSavedRun(record)
            clearResult()
            refreshContext()
            window.makeFirstResponder(input.editor)
        }
        if replacesUnsavedDraft {
            let alert = NSAlert()
            alert.messageText = "Replace current input?"
            alert.informativeText = "Your unsaved input will be replaced by the saved script. History is unchanged."
            alert.addButton(withTitle: "Edit Saved Script")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { edit() }
            }
        } else { edit() }
    }

    @objc private func runCommand(_ sender: Any?) {
        guard canRun, let runner, let expected = inspection?.target ?? target, let window = workspace,
              window.attachedSheet == nil else { return }
        let script = input.editor.string
        let saved = inspection
        let preparation = saved == nil ? worktreePlan : nil
        let token = revision
        func launch() {
            guard revision == token, canRun, inspection?.id == saved?.id,
                  (inspection?.target ?? target) == expected,
                  (saved != nil || worktreePlan == preparation), input.editor.string == script else { return }
            if let saved { adoptSavedRun(saved) }
            beginRun(runner, script: script, expected: expected, preparation: preparation)
        }
        let warning = Context.formatWarning(script)
        if warning != nil || replacesUnsavedDraft {
            let alert = NSAlert()
            alert.messageText = warning == nil ? "Replace current input and run?" : "Run this input anyway?"
            alert.informativeText = [
                warning.map { $0 + " Shell syntax and context will still be checked." },
                replacesUnsavedDraft ? "Your unsaved input will be replaced by the saved script. History is unchanged." : nil
            ].compactMap { $0 }.joined(separator: "\n\n")
            alert.addButton(withTitle: warning == nil ? "Run Again" : "Run Anyway")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { launch() }
            }
        } else { launch() }
    }

    private func beginRun(_ runner: ShellRunner, script: String, expected: Target, preparation: Context.WorktreePlan?) {
        pending?.cancel()
        revision += 1
        clearResult()
        output.resetTailFollow()
        running = true
        stopRequested = false
        launchTime = Date()
        input.editor.isEditable = false
        chooseButton.isEnabled = false
        createButton.isEnabled = false
        setFooter(project: lastHeaders?.project, target: expected,
                  message: preparation == nil ? nil : "Preparing workspace", color: .systemOrange)
        updateActions()
        updateElapsedTimer()
        runner.start(script: script, expected: expected, projects: projects, chosen: chosen, preparation: preparation)
    }

    @objc private func stopCommand(_ sender: Any?) {
        guard running, !stopRequested else { return }
        stopRequested = true
        stopButton.isEnabled = false
        statusLabel.stringValue = "Stopping…"
        runner?.stop()
    }

    private func handleRunEvent(_ event: ShellRunner.Event) {
        switch event {
        case .rejected(let reason):
            guard running else { return }
            notifyCompletion(status: .failed, duration: launchTime.map { Date().timeIntervalSince($0) },
                             exitCode: nil, id: UUID())
            running = false
            activeRecord = nil
            launchTime = nil
            input.editor.isEditable = true
            updateElapsedTimer()
            refreshContext()
            setFooter(project: lastHeaders?.project, message: reason, color: .systemRed)
            if workspace?.isVisible == true { presentError(ContextError(reason)) }
        case .update(let record, let data, let truncated):
            guard running else { return }
            #if !BASELINE_WORKSPACE
            let newBatch = record.status == .running && (motion?.wantsBatch == true) && data != currentData
            #endif
            activeRecord = record
            currentData = data
            currentTruncated = truncated
            if record.status == .running && footer.stringValue == "Preparing workspace" {
                setFooter(project: record.project, target: record.target)
            }
            if !record.status.active {
                notifyCompletion(status: record.status, duration: record.duration,
                                 exitCode: record.exitCode, id: record.id)
                running = false
                activeRecord = nil
                launchTime = nil
                currentRecord = record
                records.removeAll { $0.id == record.id }
                records.insert(record, at: 0)
                input.editor.isEditable = true
                rebuildHistory()
                completionFocus = true
                historyHint = lastRunDescription(record)
                setFooter(project: record.project, target: record.target,
                          message: record.error, color: .systemRed)
                refreshContext()
                resetOutputMode(preferCompact: true)
            }
            output.streaming = true
            #if !BASELINE_WORKSPACE
            output.publishing = newBatch
            #endif
            if workspace?.isVisible == true { renderCurrentOutput() }
            output.streaming = false
            #if !BASELINE_WORKSPACE
            output.publishing = false
            #endif
            updateActions()
            updateElapsedTimer()
            #if !BASELINE_WORKSPACE
            if !running { motion?.finish(record.status) }
            #endif
            if !running, workspace?.isVisible == true, copyButton.isEnabled { focusCopyAction() }
        }
    }

    private func focusCopyAction() {
        guard let window = workspace, copyButton.isEnabled else { return }
        if !window.makeFirstResponder(copyButton) { window.makeFirstResponder(nil) }
    }

    private func clearResult() {
        historyHint = nil
        currentRecord = nil
        resetOutputMode()
        activeRecord = nil
        currentData = Data()
        currentTruncated = false
        completionFocus = false
        if workspace != nil { renderCurrentOutput() }
    }

    private func renderCurrentOutput() {
        let text: NSMutableAttributedString
        if showingCompact, let compact = compactOutput {
            text = OutputAppearance.compact(compact.text, typography: typography)
        } else {
            let data = inspection == nil ? currentData : inspectionData
            let truncated = inspection == nil ? currentTruncated : inspectionTruncated
            text = NSMutableAttributedString(attributedString: OutputAppearance.attributed(data, truncated: truncated, typography: typography))
        }
        if !running, let error = displayedRecord?.error {
            let marker = text.length + 1
            var attributes = typography.attributes()
            attributes[.foregroundColor] = NSColor.systemRed
            text.append(NSAttributedString(string: "\n[runner error] " + error, attributes: attributes))
            text.addAttribute(.outputDiagnostic, value: NSColor.systemRed,
                              range: NSRange(location: marker, length: 1))
        }
        output.display(text, duringRun: running || (inspection == nil && currentRecord != nil && !showingCompact))
        syncOutcomeBorder()
    }

    private func resetOutputMode(preferCompact: Bool = false) {
        compactTask?.cancel()
        compactTask = nil
        compactAutoPending = false
        compactOutput = nil
        outputMode.selectedSegment = 0
        output.headingGroup.toolTip = nil
        let data = inspection == nil ? currentData : inspectionData
        let truncated = inspection == nil ? currentTruncated : inspectionTruncated
        let policy = CompactOutput.availability(preview: data, truncated: truncated)
        guard policy.offered, let record = displayedRecord, !record.status.active,
            let store = runStore
        else { return }
        let automatic = preferCompact && policy.automatic
        compactAutoPending = automatic
        scanCompact(record: record, store: store, automatic: automatic, truncated: truncated)
    }

    @objc private func changeOutputMode(_ sender: NSButton) {
        guard !running, sender.isEnabled, let record = displayedRecord,
            compactOutput?.runID == record.id
        else {
            outputMode.refreshSelection()
            return
        }
        completionFocus = true
        if outputMode.selectedSegment != sender.tag {
            outputMode.selectedSegment = sender.tag
            updateActions()
            renderCurrentOutput()
            if showingCompact {
                output.editor.scrollToBeginningOfDocument(nil)
            } else {
                output.editor.scrollToEndOfDocument(nil)
            }
        } else {
            outputMode.refreshSelection()
        }
        if copyButton.isEnabled { focusCopyAction() }
    }

    private func scanCompact(record: RunRecord, store: RunStore, automatic: Bool, truncated: Bool) {
        let file = store.logURL(record.id)
        compactTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try CompactOutput(file: file, runID: record.id) }
            guard let self else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.displayedRecord?.id == record.id else { return }
                self.compactTask = nil
                self.compactAutoPending = false
                switch result {
                case .success(let compact):
                    let presentation = compact.presentation(truncated: truncated)
                    if presentation.offered {
                        self.compactOutput = compact
                        if automatic && presentation.automatic && !self.rawCopyInProgress {
                            self.outputMode.selectedSegment = 1
                        }
                    }
                case .failure(let error):
                    self.output.headingGroup.toolTip = "Compact unavailable: " + error.localizedDescription
                    NSLog("Compact scan failed: %@", error.localizedDescription)
                }
                self.updateActions()
                if self.showingCompact {
                    self.renderCurrentOutput()
                    self.output.editor.scrollToBeginningOfDocument(nil)
                }
                if automatic, self.completionFocus, let window = self.workspace, window.isVisible,
                    self.copyButton.isEnabled, window.firstResponder !== self.output.editor
                {
                    self.focusCopyAction()
                }
            }
        }
    }

    private func syncOutcomeBorder() {
        guard output.isViewLoaded, let surface = output.view as? WorkspaceSurface else { return }
        surface.outcomeColor = running ? nil : displayedRecord.flatMap { WorkspaceAppearance.outcomeColor($0.status) }
    }

    private func updateStatus() {
        syncOutcomeBorder()
        let color: NSColor
        let symbol: String
        if running {
            let elapsed = Date().timeIntervalSince(activeRecord?.startedAt ?? launchTime ?? Date())
            let state = stopRequested || activeRecord?.status == .cancelling ? "Stopping" :
                (activeRecord?.status == .running ? "Running" : (worktreePlan == nil ? "Starting" : "Preparing workspace"))
            statusLabel.stringValue = state + " · " + durationLabel(elapsed)
            color = .controlAccentColor
            symbol = "clock"
        } else if let record = displayedRecord {
            let exit = record.exitCode.map { "Exit \($0)" } ?? "No exit status"
            let duration = record.duration.map { durationLabel($0) } ?? "Unknown duration"
            statusLabel.stringValue = record.status.rawValue.capitalized + " · " + exit + " · " + duration
            switch record.status {
            case .succeeded: color = .systemGreen; symbol = "checkmark.circle.fill"
            case .failed: color = .systemRed; symbol = "xmark.circle.fill"
            case .interrupted: color = .systemOrange; symbol = "exclamationmark.triangle.fill"
            case .cancelled: color = .secondaryLabelColor; symbol = "stop.circle.fill"
            default: color = .secondaryLabelColor; symbol = "clock"
            }
        } else {
            statusLabel.stringValue = "Ready"
            color = .secondaryLabelColor
            symbol = "circle"
        }
        #if !BASELINE_WORKSPACE
        if !running, displayedRecord != nil {
            let value = statusLabel.stringValue as NSString
            let ink = NSMutableAttributedString(string: statusLabel.stringValue, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: statusLabel.font!
            ])
            let split = value.range(of: " · ")
            if split.location != NSNotFound {
                ink.addAttribute(.foregroundColor, value: NSColor.labelColor,
                                 range: NSRange(location: 0, length: split.location))
            }
            statusLabel.attributedStringValue = ink
        } else {
            statusLabel.textColor = color
        }
        #else
        statusLabel.textColor = color
        #endif
        statusLabel.toolTip = statusLabel.stringValue
        if statusSurface.statusColor != color {
            statusSurface.statusColor = color
            statusGlyph.contentTintColor = color
        }
        #if !BASELINE_WORKSPACE
        let spin = running && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !spin { statusGlyph.image = WorkspaceAppearance.symbol(symbol, size: 12) }
        statusGlyph.isHidden = spin
        #else
        if !running || statusGlyph.image == nil { statusGlyph.image = WorkspaceAppearance.symbol(symbol, size: 12) }
        statusGlyph.isHidden = running
        #endif
    }

    private func durationLabel(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        if seconds >= 60 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%.1fs", max(0, duration))
    }

    private func updateElapsedTimer() {
        #if !BASELINE_WORKSPACE
        let showing = workspace?.isVisible == true && workspace?.occlusionState.contains(.visible) == true
        motion?.sync(visible: showing, running: running)
        let visible = running && showing
        #else
        let visible = running && workspace?.isVisible == true
        #endif
        #if !BASELINE_WORKSPACE
        let spin = visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        spinner.isHidden = !spin
        statusGlyph.isHidden = spin
        if spin { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        #else
        spinner.isHidden = !visible
        statusGlyph.isHidden = running
        if visible { spinner.startAnimation(nil) }
        #endif
        if visible {
            if elapsedTimer == nil {
                elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.updateStatus() }
            }
        } else {
            spinner.stopAnimation(nil)
            elapsedTimer?.invalidate()
            elapsedTimer = nil
        }
    }

    // MARK: - Immutable history and reports

    private func lastRunDescription(_ record: RunRecord) -> String {
        let date = record.finishedAt ?? record.startedAt
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        let relative = Date().timeIntervalSince(date) < 60 ? "just now" : formatter.localizedString(for: date, relativeTo: Date())
        let exit = record.exitCode.map { "Exit \($0)" } ?? record.status.rawValue.capitalized
        return "Last run \(relative) · \(exit)"
    }

    private func rebuildHistory() {
        historyButton.title = inspection == nil ? "History" : "Saved Run"
        historyButton.isEnabled = !running && !creating && !rawCopyInProgress && !records.isEmpty
    }

    @objc private func showHistory(_ sender: NSButton) {
        guard !running, !creating, !rawCopyInProgress else { return }
        completionFocus = false
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = NSMenuItem(title: "Current Input", action: #selector(selectHistory(_:)), keyEquivalent: "")
        current.target = self
        current.state = inspection == nil ? .on : .off
        menu.addItem(current)
        if !records.isEmpty { menu.addItem(.separator()) }
        for record in records.prefix(100) {
            let project = record.project ?? URL(fileURLWithPath: record.target.path).lastPathComponent
            let date = record.startedAt.formatted(date: .abbreviated, time: .shortened)
            let title = "\(project) · \(date) · \(record.status.rawValue.capitalized)"
            let item = NSMenuItem(title: title, action: #selector(selectHistory(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = record.id.uuidString
            item.state = inspection?.id == record.id ? .on : .off
            item.toolTip = [record.target.path, record.target.branch].compactMap { $0 }.joined(separator: " · ")
            menu.addItem(item)
        }
        modalDepth += 1
        defer { modalDepth -= 1 }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 5), in: sender)
        hideAfterFocusLoss()
    }

    @objc private func selectHistory(_ sender: NSMenuItem) {
        guard !running, !creating, !rawCopyInProgress, let store = runStore else { rebuildHistory(); return }
        guard let id = sender.representedObject as? String,
              let record = records.first(where: { $0.id.uuidString == id }) else {
            restoreDraft()
            return
        }
        pending?.cancel()
        revision += 1
        if inspection == nil { savedDraft = input.editor.string }
        setBusy(true)
        completionFocus = false
        contextQueue.async {
            let loaded = Result { () -> (String, Data, Bool) in
                let script = try store.script(record.id)
                let data = try store.preview(record.id)
                let size = (try FileManager.default.attributesOfItem(atPath: store.logURL(record.id).path)[.size] as? NSNumber)?.uint64Value ?? 0
                return (script, data, size > UInt64(RunStore.previewLimit))
            }
            DispatchQueue.main.async {
                switch loaded {
                case .success(let (script, data, truncated)):
                    self.inspection = record
                    self.inspectionData = data
                    self.inspectionTruncated = truncated
                    self.rebuildHistory()
                    self.input.editor.string = script
                    self.syntaxDiagnostic = nil
                    self.typography.apply(to: self.input.editor)
                    self.highlightScript(script)
                    self.setBusy(false)
                    self.input.editor.isEditable = false
                    self.setFooter(project: record.project, target: record.target, message: "Viewing saved run",
                                   detail: ["Viewing saved run", record.error].compactMap { $0 }.joined(separator: "\n"))
                    self.resetOutputMode()
                    self.renderCurrentOutput()
                    self.updateActions()
                case .failure(let error):
                    self.setBusy(false)
                    self.rebuildHistory()
                    self.presentError(error)
                }
            }
        }
    }

    private func restoreDraft() {
        guard inspection != nil else { rebuildHistory(); return }
        inspection = nil
        inspectionData = Data()
        inspectionTruncated = false
        input.editor.string = savedDraft ?? ""
        typography.apply(to: input.editor)
        savedDraft = nil
        input.editor.isEditable = true
        completionFocus = currentRecord != nil
        rebuildHistory()
        resetOutputMode()
        renderCurrentOutput()
        refreshContext()
        workspace?.makeFirstResponder(input.editor)
    }

    @objc private func copyAndClose(_ sender: Any?) {
        guard copyButton.isEnabled, let record = displayedRecord, let store = runStore else { return }
        let compact = showingCompact ? compactOutput : nil
        guard !showingCompact || compact?.runID == record.id else { return }
        let historical = inspection != nil
        rawCopyInProgress = true
        input.editor.isEditable = false
        updateActions()
        contextQueue.async {
            let result = Result { try store.report(record, compact: compact) }
            DispatchQueue.main.async {
                self.rawCopyInProgress = false
                self.input.editor.isEditable = self.inspection == nil
                switch result {
                case .success(let report):
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    guard pasteboard.setString(report, forType: .string) else {
                        self.updateActions()
                        self.presentError(ContextError("Cannot write report to clipboard."))
                        return
                    }
                    self.acknowledgeCompletionNotification(id: record.id.uuidString)
                    if historical { self.restoreDraft() }
                    else {
                        self.pending?.cancel()
                        self.revision += 1
                        self.clearResult()
                        self.captured = false
                        self.input.editor.string = ""
                        self.typography.apply(to: self.input.editor)
                        self.chosen = nil
                        self.replayTarget = nil
                        self.lastHeaders = nil
                        self.invalidateContextPreview()
                        self.setFooter(message: "Capture a shell snippet to begin.")
                    }
                    self.updateActions()
                    self.dismiss()
                case .failure(let error): self.updateActions(); self.presentError(error)
                }
            }
        }
    }

    @objc private func copyRawOutput(_ sender: Any?) {
        guard !running, !creating, !rawCopyInProgress, let record = displayedRecord,
            !record.status.active, let store = runStore
        else { return }
        completionFocus = false
        rawCopyInProgress = true
        updateActions()
        contextQueue.async {
            let result = Result { String(decoding: try store.rawOutput(record.id), as: UTF8.self) }
            DispatchQueue.main.async {
                self.rawCopyInProgress = false
                self.updateActions()
                switch result {
                case .success(let text):
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    if pasteboard.setString(text, forType: .string) {
                        self.acknowledgeCompletionNotification(id: record.id.uuidString)
                    } else {
                        self.presentError(ContextError("Cannot copy raw output."))
                    }
                case .failure(let error): self.presentError(error)
                }
            }
        }
    }

    @objc private func revealLog(_ sender: Any?) {
        guard !running, !creating, !rawCopyInProgress, let record = displayedRecord,
            !record.status.active, let store = runStore
        else { return }
        completionFocus = false
        NSWorkspace.shared.activateFileViewerSelecting([store.logURL(record.id)])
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

    func windowDidResignKey(_ notification: Notification) { hideAfterFocusLoss() }

    func applicationDidResignActive(_ notification: Notification) { hideAfterFocusLoss() }

    private func hideAfterFocusLoss() {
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
        compactTask?.cancel()
        elapsedTimer?.invalidate()
        #if !BASELINE_WORKSPACE
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        #endif
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    @objc private func quit(_ sender: Any?) {
        if running {
            showWorkspace()
            presentError(ContextError("A command is running. Stop it or wait for completion before quitting."))
        } else { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
