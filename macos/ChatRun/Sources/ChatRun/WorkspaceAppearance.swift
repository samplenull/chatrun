import AppKit
import QuartzCore
import ChatRunCore

/// Small AppKit surfaces; resolve dynamic colors when the effective appearance changes.
final class WorkspaceSurface: NSView {
    enum Role { case pane, status }
    #if !BASELINE_WORKSPACE
    var trailingPane = false
    #endif
    private let role: Role
    var statusColor: NSColor? { didSet { updateLayer() } }
    var outcomeColor: NSColor? {
        didSet {
            guard oldValue != outcomeColor else { return }
            layer?.removeAnimation(forKey: "outcomeBorder")
            updateLayer()
        }
    }

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            switch role {
            case .pane:
                #if !BASELINE_WORKSPACE
                layer?.maskedCorners = trailingPane ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] :
                    [.layerMinXMinYCorner, .layerMinXMaxYCorner]
                #endif
                layer?.cornerRadius = 12
                layer?.masksToBounds = true
                layer?.borderWidth = 1
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.borderColor = (outcomeColor?.withAlphaComponent(dark ? 0.70 : 0.78)
                    ?? NSColor.labelColor.withAlphaComponent(dark ? 0.11 : 0.12)).cgColor
                CATransaction.commit()
                layer?.backgroundColor = (dark
                    ? NSColor(srgbRed: 0.115, green: 0.124, blue: 0.14, alpha: 1)
                    : NSColor.textBackgroundColor).cgColor
                #if !BASELINE_WORKSPACE
                if dark { layer?.backgroundColor = NSColor(srgbRed: 0.086, green: 0.129, blue: 0.173, alpha: 1).cgColor }
                #endif
            case .status:
                let color = statusColor ?? .secondaryLabelColor
                layer?.cornerRadius = 10
                layer?.backgroundColor = color.withAlphaComponent(dark ? 0.13 : 0.09).cgColor
                layer?.borderWidth = 0
            }
        }
    }
}

enum WorkspaceAppearance {
    static func outcomeColor(_ status: RunRecord.Status) -> NSColor? {
        switch status {
        case .succeeded: return .systemGreen
        case .failed: return .systemRed
        case .cancelled, .interrupted: return .systemOrange
        default: return nil
        }
    }

    static func symbol(_ name: String, size: CGFloat = 14) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    static func action(_ button: NSButton, primary: Bool = false, destructive: Bool = false) {
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.imagePosition = .imageLeading
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        #if compiler(>=6.2) && BASELINE_WORKSPACE
        if #available(macOS 26.0, *) {
            button.bezelStyle = .glass
        }
        #endif
        tint(button, primary: primary, destructive: destructive)
        button.contentTintColor = nil
    }

    static func tint(_ button: NSButton, primary: Bool = false, destructive: Bool = false) {
        let color: NSColor? = destructive ? .systemRed : (primary ? .controlAccentColor : nil)
        #if !BASELINE_WORKSPACE
        // Keep a clear silhouette on the principal action even on hosts where
        // glass loses its backing. Never use keyEquivalent to style a button.
        let emphasized = primary || destructive
        if button.isBordered != emphasized { button.isBordered = emphasized }
        #endif
        #if !BASELINE_WORKSPACE && compiler(>=6.2)
        if #available(macOS 26, *) {
            let prominence: NSTintProminence = emphasized ? .primary : .none
            if button.tintProminence != prominence { button.tintProminence = prominence }
        }
        #endif
        if button.bezelColor != color { button.bezelColor = color }
    }

    static func subtle(_ button: NSButton, symbol name: String, help: String) {
        action(button)
        button.title = ""
        button.image = symbol(name)
        button.imagePosition = .imageOnly
        button.toolTip = help
        button.setAccessibilityLabel(help)
    }
}
