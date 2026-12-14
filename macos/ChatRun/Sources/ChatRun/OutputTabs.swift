import AppKit

/// Native buttons with a quiet selected background and a full-width hit target.
private final class OutputTabButton: NSButton {
    private let tabTitle: String

    init(_ title: String, index: Int, width: CGFloat) {
        tabTitle = title
        super.init(frame: .zero)
        self.title = title
        tag = index
        setButtonType(.onOff)
        isBordered = false
        controlSize = .regular
        alignment = .center
        font = .systemFont(ofSize: 13, weight: .medium)
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 32),
        ])
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refreshStyle() {
        let selected = state == .on
        let color: NSColor = selected ? .labelColor : (isEnabled ? .secondaryLabelColor : .tertiaryLabelColor)
        attributedTitle = NSAttributedString(
            string: tabTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .medium),
                .foregroundColor: color,
            ])
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshStyle()
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected || isHighlighted {
            let rect = bounds.insetBy(dx: 2, dy: 2)
            NSColor.labelColor.withAlphaComponent(selected ? 0.07 : 0.04).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            if selected {
                NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
                let indicator = NSRect(
                    x: rect.minX + 12, y: isFlipped ? rect.maxY - 2 : rect.minY,
                    width: rect.width - 24, height: 2)
                NSBezierPath(roundedRect: indicator, xRadius: 1, yRadius: 1).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

final class OutputTabs: NSStackView {
    private let output = OutputTabButton("Output", index: 0, width: 92)
    private let compact = OutputTabButton("Compact", index: 1, width: 104)
    var selectedSegment = 0 {
        didSet {
            if oldValue != selectedSegment { refreshSelection() }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .horizontal
        alignment = .centerY
        spacing = 4
        addArrangedSubview(output)
        addArrangedSubview(compact)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshSelection()
        output.toolTip = "Show the original preview and copy the standard report (⌃Tab)"
        compact.toolTip = "Show numbered excerpts and copy the compact report (⌃Tab)"
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(target: AnyObject, action: Selector) {
        for button in [output, compact] {
            button.target = target
            button.action = action
        }
    }

    /// Route keyboard switching through the same action as a tab click.
    func switchToOtherTab() -> Bool {
        guard !isHidden, output.isEnabled, compact.isEnabled else { return false }
        let next = selectedSegment == 0 ? compact : output
        next.performClick(nil)
        return true
    }

    func refreshSelection() {
        for button in [output, compact] {
            button.state = button.tag == selectedSegment ? .on : .off
            button.refreshStyle()
        }
    }

    func setAvailability(output: Bool, compact: Bool) {
        guard self.output.isEnabled != output || self.compact.isEnabled != compact else { return }
        self.output.isEnabled = output
        self.compact.isEnabled = compact
        refreshSelection()
    }
}
