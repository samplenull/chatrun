import AppKit

/// Native buttons with a tab-specific appearance and generous click targets.
/// Keep the selected tab distinct even while switching is temporarily disabled.
private final class OutputTabButton: NSButton {
    private let tabTitle: String
    init(_ title: String, symbol: String, index: Int, width: CGFloat) {
        tabTitle = title
        super.init(frame: .zero)
        self.title = title
        tag = index
        setButtonType(.onOff)
        isBordered = false
        controlSize = .large
        image = WorkspaceAppearance.symbol(symbol, size: 13)
        imagePosition = .imageLeading
        font = .systemFont(ofSize: 13, weight: .semibold)
        setAccessibilityLabel(title)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 34)
        ])
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refreshStyle() {
        let color: NSColor = state == .on ? .labelColor :
            (isEnabled ? .secondaryLabelColor : .tertiaryLabelColor)
        attributedTitle = NSAttributedString(string: tabTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: color
        ])
        contentTintColor = color
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshStyle()
    }

    override func draw(_ dirtyRect: NSRect) {
        if state == .on || isHighlighted {
            let rect = bounds.insetBy(dx: 1, dy: 1)
            NSColor.controlAccentColor.withAlphaComponent(state == .on ? 0.16 : 0.08).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            if state == .on {
                NSColor.controlAccentColor.setFill()
                let indicator = NSRect(x: rect.minX + 10, y: isFlipped ? rect.maxY - 3 : rect.minY + 1,
                                       width: rect.width - 20, height: 2)
                NSBezierPath(roundedRect: indicator, xRadius: 1, yRadius: 1).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

final class OutputTabs: NSStackView {
    private let output = OutputTabButton("Output", symbol: "text.alignleft", index: 0, width: 96)
    private let compact = OutputTabButton("Compact", symbol: "line.3.horizontal.decrease", index: 1, width: 108)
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
        resetCompactHelp()
        output.toolTip = "Show the original preview and copy the standard report"
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(target: AnyObject, action: Selector) {
        for button in [output, compact] {
            button.target = target
            button.action = action
        }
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

    func setCompactHelp(_ help: String) { compact.toolTip = help }
    func resetCompactHelp() {
        setCompactHelp("Read the completed saved log and copy numbered excerpts")
    }
}
