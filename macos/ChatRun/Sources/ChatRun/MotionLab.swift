#if !BASELINE_WORKSPACE
import AppKit
import ChatRunCore

private final class InkOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    init(above scroll: NSScrollView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        scroll.superview!.addSubview(self, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            topAnchor.constraint(equalTo: scroll.topAnchor),
            bottomAnchor.constraint(equalTo: scroll.bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// One overlay per pane. No event interception, document attributes or animation timers.
final class MotionLab: NSObject {
    enum Batch: String, CaseIterable {
        case none = "None", reveal = "Soft reveal", sweep = "Light sweep"
        case phosphor = "Phosphor", aurora = "Aurora · Metal"
    }
    enum Feature: String, CaseIterable {
        case line = "Caret line", focus = "Focus accent", rail = "Running light"
        case result = "Outcome pulse", follow = "Ease small tail steps"
    }
    static let mint = NSColor(srgbRed: 0.50, green: 0.94, blue: 0.81, alpha: 1)
    static let sample = #"""
    # Motion study · choose a folder, then press ⌘↩
    # Change exit 0 to exit 1 to preview failure.
    for stage in resolve compile link verify; do
      printf '\033[1;36m◆  %s\033[0m\n' "$stage"
      for i in {1..12}; do
        printf '  \033[32m+\033[0m  module %02d  -  %s  -  ready\n' "$i" "$stage"
        sleep 0.18
      done
    done
    printf '\033[1;32mAll checks complete.\033[0m\n'
    exit 0
    """#

    private let input: NSTextView
    private let output: NSTextView
    private let left: InkOverlay
    private let right: InkOverlay
    private let stripe = CALayer()
    private let focus = CAGradientLayer()
    private let rail = CAGradientLayer()
    private let burst = CAGradientLayer()
    private let glyphs = CATextLayer()
    private let outcomeSurface: WorkspaceSurface
    private let status: NSView
    private let defaults: UserDefaults
    private var active = false
    private var visible = false
    private var lastBurst = -Double.infinity
    private var lastFocus = false
    private var baking = false
    private(set) var unavailable = false
    private(set) var flight: Aurora.Flight?
    private(set) var batches = 0
    private(set) var enabled: Bool
    private(set) var batch: Batch
    private var features: Set<Feature>
    var onSample: (() -> Void)?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var animating: Bool { enabled && visible && !reduced }
    var follows: Bool { animating && active && features.contains(.follow) }
    var wantsBatch: Bool { animating && active && (batch != .none || follows) }

    init(input: NSTextView, output: NSTextView, status: NSView, outcomeSurface: WorkspaceSurface,
         defaults: UserDefaults = .standard) {
        self.outcomeSurface = outcomeSurface
        self.input = input
        self.output = output
        self.status = status
        self.defaults = defaults
        enabled = defaults.object(forKey: "effects") as? Bool ?? true
        batch = Batch(rawValue: defaults.string(forKey: "batch") ?? "") ?? .sweep
        features = Set(Feature.allCases.filter { defaults.object(forKey: $0.rawValue) as? Bool ?? true })
        left = InkOverlay(above: input.enclosingScrollView!)
        right = InkOverlay(above: output.enclosingScrollView!)
        super.init()
        stripe.backgroundColor = Self.mint.withAlphaComponent(0.08).cgColor
        left.postsFrameChangedNotifications = true
        left.layer?.addSublayer(stripe)
        focus.colors = [Self.mint.cgColor, Self.mint.withAlphaComponent(0).cgColor]
        focus.startPoint = CGPoint(x: 0, y: 0.5)
        focus.endPoint = CGPoint(x: 1, y: 0.5)
        focus.autoresizingMask = [.layerWidthSizable, .layerMinYMargin]
        left.layer?.addSublayer(focus)
        for layer in [rail, burst] {
            layer.opacity = 0
            right.layer?.addSublayer(layer)
        }
        glyphs.opacity = 0
        right.layer?.addSublayer(glyphs)
        rail.colors = [NSColor.clear.cgColor, NSColor.systemIndigo.cgColor,
                       Self.mint.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        rail.locations = [0, 0.46, 0.79, 0.92, 1]
        rail.startPoint = CGPoint(x: 0, y: 0.5)
        rail.endPoint = CGPoint(x: 1, y: 0.5)
        rail.autoresizingMask = [.layerWidthSizable, .layerMinYMargin]
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(updateCaret), name: NSTextView.didChangeSelectionNotification, object: input)
        center.addObserver(self, selector: #selector(updateCaret), name: NSText.didChangeNotification, object: input)
        center.addObserver(self, selector: #selector(updateCaret), name: NSView.boundsDidChangeNotification,
                           object: input.enclosingScrollView?.contentView)
        center.addObserver(self, selector: #selector(updateCaret), name: NSView.frameDidChangeNotification, object: left)
        center.addObserver(self, selector: #selector(stopBurst), name: NSScrollView.willStartLiveScrollNotification,
                           object: output.enclosingScrollView)
        center.addObserver(self, selector: #selector(selectionChanged), name: NSTextView.didChangeSelectionNotification,
                           object: output)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reset),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func observe(_ window: NSWindow) {
        NotificationCenter.default.addObserver(self, selector: #selector(checkFocus),
                                               name: NSWindow.didUpdateNotification, object: window)
    }

    func menu(sampleAllowed: Bool) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ checked: Bool = false) {
            let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        add("Effects off", "off", !enabled)
        add("Effects on", "on", enabled)
        if reduced { menu.addItem(.sectionHeader(title: "Reduce Motion is active")) }
        menu.addItem(.sectionHeader(title: "New output"))
        for style in Batch.allCases {
            let suffix = style == .aurora && unavailable ? " (sweep fallback)" : ""
            add(style.rawValue + suffix, style.rawValue, style == batch)
        }
        menu.addItem(.sectionHeader(title: "Combine"))
        for feature in Feature.allCases { add(feature.rawValue, feature.rawValue, features.contains(feature)) }
        if !active && animating && batch != .none {
            menu.addItem(.separator())
            add("Preview light · no command", "preview")
        }
        if sampleAllowed {
            menu.addItem(.separator())
            add("Load example input", "sample")
        }
        return menu
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        if key == "sample" { onSample?(); return }
        if key == "preview" {
            preview()
            return
        }
        if key == "on" { enabled = true }
        if key == "off" { enabled = false }
        if let style = Batch(rawValue: key) {
            batch = style
            enabled = true
        }
        if let feature = Feature(rawValue: key) {
            if !features.insert(feature).inserted { features.remove(feature) }
            defaults.set(features.contains(feature), forKey: key)
        }
        defaults.set(enabled, forKey: "effects")
        defaults.set(batch.rawValue, forKey: "batch")
        reset()
        if Batch(rawValue: key) != nil && !active { preview() }
    }

    func sync(visible: Bool, running: Bool) {
        guard visible != self.visible || active != running else { return }
        self.visible = visible
        active = running
        reset()
    }

    private func preview() {
        guard animating, !active, batch != .none else { return }
        let width = right.bounds.width
        // A finite audition above the text. Never fabricate output or run status.
        if features.contains(.rail) {
            runLight(loop: false)
        }
        let row = CGRect(x: 0, y: right.bounds.height - 42, width: width, height: 20)
        paint(row: row, height: 20, preview: true)
    }

    private func runLight(loop: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = right.bounds.width
        rail.frame = CGRect(x: 0, y: right.bounds.height - 2, width: width, height: 2)
        let travel = CABasicAnimation(keyPath: "transform.translation.x")
        travel.fromValue = -width
        travel.toValue = width
        travel.duration = loop ? 2.4 : 1.2
        if loop {
            rail.opacity = 1
            travel.repeatCount = .infinity
        } else {
            fade(rail, from: 1, to: 1, duration: travel.duration)
        }
        rail.add(travel, forKey: "travel")
    }

    @objc private func reset() {
        stopBurst()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rail.removeAllAnimations()
        rail.opacity = 0
        outcomeSurface.layer?.removeAnimation(forKey: "outcomeBorder")
        focus.removeAllAnimations()
        status.layer?.removeAnimation(forKey: "outcome")
        updateCaret()
        guard animating else { return }
        if batch == .aurora, !baking, !unavailable, flight == nil {
            baking = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let flight = try? Aurora.bake()
                DispatchQueue.main.async {
                    self?.baking = false
                    self?.flight = flight
                    self?.unavailable = flight == nil
                }
            }
        }
        if active && features.contains(.rail) { runLight(loop: true) }
    }

    @objc private func checkFocus() {
        guard visible && enabled else { return }
        if lastFocus != (input.window?.firstResponder === input && input.isEditable && input.window?.isKeyWindow == true) {
            updateCaret()
        }
    }

    @objc private func updateCaret() {
        guard enabled || !stripe.isHidden || lastFocus else { return }
        let focused = visible && enabled && input.isEditable && input.window?.isKeyWindow == true &&
            input.window?.firstResponder === input
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        focus.frame = CGRect(x: 0, y: left.bounds.height - 2, width: left.bounds.width, height: 2)
        focus.opacity = focused && features.contains(.focus) ? 0.9 : 0
        if lastFocus != focused && animating && features.contains(.focus) {
            fade(focus, from: focused ? 0 : 0.9, to: focus.opacity, duration: 0.13)
        }
        lastFocus = focused
        stripe.isHidden = true
        guard focused, features.contains(.line), !input.hasMarkedText(), input.selectedRange().length == 0,
              let layout = input.layoutManager, let storage = input.textStorage else { return }
        let offset = input.selectedRange().location
        guard offset <= storage.length else { return }
        var rect: NSRect
        if offset == storage.length && (offset == 0 || (storage.string as NSString).character(at: offset - 1) == 10) {
            rect = layout.extraLineFragmentRect
        } else {
            let index = layout.glyphIndexForCharacter(at: min(offset, storage.length - 1))
            rect = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
        }
        let converted = left.convert(rect.offsetBy(dx: 0, dy: input.textContainerOrigin.y), from: input)
        stripe.frame = CGRect(x: 0, y: converted.minY, width: left.bounds.width, height: converted.height)
        stripe.isHidden = false
    }

    private func fade(_ layer: CALayer, from: Float, to: Float = 0, duration: Double) {
        let effect = CABasicAnimation(keyPath: "opacity")
        effect.fromValue = from
        effect.toValue = to
        effect.duration = duration
        effect.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(effect, forKey: "fade")
    }

    func finish(_ outcome: RunRecord.Status) {
        guard animating && features.contains(.result),
              let layer = outcomeSurface.layer,
              let color = WorkspaceAppearance.outcomeColor(outcome) else { return }
        outcomeSurface.outcomeColor = color
        outcomeSurface.updateLayer()
        guard let settled = layer.borderColor else { return }
        outcomeSurface.effectiveAppearance.performAsCurrentDrawingAppearance {
            let bright = color.cgColor
            let width = CAKeyframeAnimation(keyPath: "borderWidth")
            width.values = [1, 4, 2.3, 3.2, 1]
            width.keyTimes = [0, 0.16, 0.38, 0.55, 1]
            width.duration = 0.85
            let ink = CAKeyframeAnimation(keyPath: "borderColor")
            ink.values = [settled, bright, color.withAlphaComponent(0.8).cgColor, bright, settled]
            ink.keyTimes = width.keyTimes
            ink.duration = width.duration
            let group = CAAnimationGroup()
            group.animations = [width, ink]
            group.duration = width.duration
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(group, forKey: "outcomeBorder")
        }
        let settle = CABasicAnimation(keyPath: "transform.scale")
        settle.fromValue = 0.95
        settle.toValue = 1
        settle.duration = 0.16
        status.layer?.add(settle, forKey: "outcome")
    }

    @objc private func selectionChanged() {
        if output.selectedRange().length != 0 { stopBurst() }
    }

    @objc private func stopBurst() {
        burst.removeAllAnimations()
        glyphs.removeAllAnimations()
        glyphs.string = nil
        output.enclosingScrollView?.layer?.removeAnimation(forKey: "tail")
    }

    func landed(delta: CGFloat) {
        guard active, animating, output.selectedRange().length == 0,
              let scroll = output.enclosingScrollView, let window = output.window else { return }
        let height = output.font.map { font in
            let natural = output.layoutManager?.defaultLineHeight(for: font) ?? ceil(font.pointSize * 1.3)
            let multiplier = output.defaultParagraphStyle?.lineHeightMultiple ?? 1
            return ceil(natural * max(1, multiplier))
        } ?? 20
        if follows && delta > 0 && delta < height * 3 {
            // Model position commits synchronously. Only ease a few points of visual displacement.
            let ease = CABasicAnimation(keyPath: "transform.translation.y")
            ease.fromValue = -min(4, delta)
            ease.toValue = 0
            ease.duration = 0.075
            ease.timingFunction = CAMediaTimingFunction(name: .easeOut)
            scroll.layer?.add(ease, forKey: "tail")
        }
        let now = CACurrentMediaTime()
        guard batch != .none, now - lastBurst >= (batch == .aurora ? 0.39 : 0.13),
              let storage = output.textStorage, storage.length > 0 else { return }
        lastBurst = now
        batches += 1
        let value = storage.string as NSString
        let end = storage.length - (value.character(at: storage.length - 1) == 10 ? 1 : 0)
        guard end > 0 else { return }
        let last = value.rangeOfComposedCharacterSequence(at: end - 1)
        let pos = output.firstRect(forCharacterRange: last, actualRange: nil)
        let row = right.convert(window.convertFromScreen(pos), from: nil)
        paint(row: row, height: height, preview: false)
    }

    private func paint(row: CGRect, height: CGFloat, preview: Bool) {
        let y = min(max(0, row.minY - 4), right.bounds.height - height)
        let width = right.bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        burst.removeAllAnimations()
        burst.colors = nil
        burst.frame = CGRect(x: 0, y: y, width: width, height: height * 1.6)
        burst.startPoint = CGPoint(x: 0, y: 0.5)
        burst.endPoint = CGPoint(x: 1, y: 0.5)
        if batch == .aurora, let flight {
            burst.frame = CGRect(x: 0, y: max(0, y - 12), width: width, height: 68)
            let frames = CAKeyframeAnimation(keyPath: "contents")
            frames.values = flight.images
            frames.duration = preview ? 0.85 : 0.39
            frames.calculationMode = .discrete
            burst.add(frames, forKey: "flight")
            fade(burst, from: 0.88, to: 0.88, duration: frames.duration)
        } else if batch == .reveal {
            burst.colors = [Self.mint.cgColor, NSColor.clear.cgColor]
            fade(burst, from: 0.16, duration: preview ? 0.45 : 0.14)
        } else if batch == .phosphor {
            // Duplicate only one bounded, unwrapped ASCII row. Never tint the actual log.
            guard let window = output.window else { return }
            if preview {
                glyphs.contentsScale = window.backingScaleFactor
                glyphs.frame = CGRect(x: 18, y: row.minY, width: width - 36, height: 24)
                glyphs.string = NSAttributedString(string: "✦  ·   ✧    ·     ✦       ·        ✧", attributes:
                    [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: Self.mint])
                fade(glyphs, from: 1, duration: 0.7)
                return
            }
            let value = output.string as NSString
            guard value.length > 0 else { return }
            let end = value.length - (value.character(at: value.length - 1) == 10 ? 1 : 0)
            guard end > 0 else { return }
            // Search no further back than the maximum eligible glyph run.
            let tail = NSRange(location: max(0, end - 129), length: min(end, 129))
            let newline = value.range(of: "\n", options: .backwards, range: tail)
            let range = newline.location == NSNotFound ? tail :
                NSRange(location: NSMaxRange(newline), length: end - NSMaxRange(newline))
            let count = end - range.location
            guard count > 0, count <= 128, let font = output.font else { return }
            let string = value.substring(with: NSRange(location: range.location, length: count))
            let start = output.textContainerOrigin.x + (output.textContainer?.lineFragmentPadding ?? 0)
            guard string.utf8.allSatisfy({ $0 >= 32 && $0 <= 126 }),
                  (string as NSString).size(withAttributes: [.font: font]).width < width - 2 * start else { return }
            glyphs.contentsScale = window.backingScaleFactor
            glyphs.frame = CGRect(x: start, y: row.minY, width: width - start, height: row.height)
            glyphs.string = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: Self.mint])
            glyphs.shadowColor = Self.mint.cgColor
            glyphs.shadowOpacity = 1
            glyphs.shadowRadius = 3
            glyphs.shadowOffset = .zero
            fade(glyphs, from: 0.52, duration: 0.15)
        } else {
            burst.colors = [NSColor.clear.cgColor, Self.mint.cgColor, NSColor.clear.cgColor]
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.fromValue = -width * 0.48
            sweep.toValue = width * 0.5
            sweep.duration = preview ? 0.6 : 0.18
            burst.add(sweep, forKey: "sweep")
            fade(burst, from: 0.26, duration: sweep.duration)
        }
    }
}
#endif
