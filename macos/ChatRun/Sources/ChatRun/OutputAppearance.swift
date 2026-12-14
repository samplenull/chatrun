import AppKit
import ChatRunCore

extension NSAttributedString.Key {
    static let outputDiagnostic = NSAttributedString.Key("ChatRun.outputDiagnostic")
}

/// Paint only visible diagnostic rows in a separate, noninteractive view.
/// TextKit's background drawing is clipped to text fragments on some macOS releases.
final class DiagnosticGutter: NSView {
    private weak var editor: NSTextView?

    init(editor: NSTextView, scroll: NSScrollView) {
        self.editor = editor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        let clip = scroll.contentView
        scroll.superview!.addSubview(self, positioned: .above, relativeTo: scroll)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            topAnchor.constraint(equalTo: clip.topAnchor),
            bottomAnchor.constraint(equalTo: clip.bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let editor, let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage, storage.length > 0 else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.convert(bounds, from: self).offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        guard glyphs.length > 0 else { return }
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.outputDiagnostic, in: chars) { value, range, _ in
            guard let color = value as? NSColor, range.location < storage.length else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: origin.x, dy: origin.y)
            let rect = self.convert(row, from: editor)
            let marker = NSRect(x: 7, y: rect.minY + 3, width: 3, height: max(3, rect.height - 6))
            guard marker.intersects(self.bounds) else { return }
            color.setFill()
            NSBezierPath(roundedRect: marker, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

enum OutputAppearance {
    private static let colors: [OutputHighlight.Role: NSColor] = {
        let values: [(OutputHighlight.Role, UInt32, UInt32)] = [
            (.error, 0xF08B91, 0xAB303B), (.errorMessage, 0xD8A0A5, 0x94464C), (.warning, 0xE9C38B, 0x95520D),
            (.success, 0x8ADDB0, 0x346B39), (.progress, 0x8BB7DF, 0x275AA8),
            (.detail, 0x8FA5BA, 0x626F80), (.reference, 0xA3C8FE, 0x275AA8),
            (.addition, 0x8ADDB0, 0x346B39), (.deletion, 0xF08B91, 0xAB303B),
            (.modified, 0xE9C38B, 0x95520D)
        ]
        return Dictionary(uniqueKeysWithValues: values.map { role, dark, light in
            (role, NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
        })
    }()

    private static func highlight(_ result: NSMutableAttributedString, compact: Bool = false) {
        let presentation = OutputHighlight.classify(result.string, compact: compact)
        for span in presentation.spans {
            if let color = colors[span.role] {
                result.addAttribute(.foregroundColor, value: color, range: span.range)
            }
            if span.role == .error || span.role == .success,
               let font = result.attribute(.font, at: span.range.location, effectiveRange: nil) as? NSFont {
                result.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: span.range)
            }
        }
        for marker in presentation.diagnostics {
            if let color = colors[marker.role] {
                result.addAttribute(.outputDiagnostic, value: color, range: marker.range)
            }
        }
    }

    // Keep generated line labels and the header visually separate from the log.
    private static let annotations = try! NSRegularExpression(pattern:
        #"(?m)^(?:\[.*\]$|\d+(?:–\d+ ×\d+)?: )"#)

    static func compact(_ text: String, typography: WorkspaceTypography) -> NSMutableAttributedString {
        var attributes = typography.attributes()
        attributes[.foregroundColor] = NSColor.labelColor
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        let range = NSRange(location: 0, length: result.length)
        for match in annotations.matches(in: text, range: range) {
            result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
        }
        highlight(result, compact: true)
        return result
    }

    static func attributed(_ data: Data, truncated: Bool, typography: WorkspaceTypography) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let regular = typography.attributes()
        let emphasized = typography.attributes(bold: true)
        func append(_ text: String, color: NSColor, bold: Bool = false) {
            var attributes = bold ? emphasized : regular
            attributes[.foregroundColor] = color
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        if truncated { append("[Earlier output omitted · full raw log saved]\n", color: .secondaryLabelColor) }
        var explicitColors: [(NSRange, NSColor)] = []
        for span in OutputText.spans(data) {
            let start = result.length
            append(span.text, color: .labelColor, bold: span.bold)
            if let color = span.color {
                explicitColors.append((NSRange(location: start, length: result.length - start), ansi(color)))
            }
        }
        highlight(result)
        // The tool's explicit ANSI color always takes precedence.
        for (range, color) in explicitColors {
            result.addAttribute(.foregroundColor, value: color, range: range)
        }
        return result
    }

    private static func ansi(_ color: OutputText.Color) -> NSColor {
        func rgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        }
        switch color {
        case .rgb(let r, let g, let b): return rgb(r, g, b)
        case .indexed(let index):
            if index < 16 {
                return NSColor(name: nil) { appearance in
                    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    let palette: [UInt32] = dark
                        ? [0x929BAA, 0xF08B91, 0xA8D6A0, 0xE9C38B, 0x91B6F5, 0xC5A9F5, 0x8BCBE8, 0xDFE4EC,
                           0xA0A8B6, 0xFFADB0, 0xBDE8B4, 0xF8D59A, 0xABCAFF, 0xD8BEFF, 0xA8E4F3, 0xF4F6FA]
                        : [0x30343B, 0xAB303B, 0x346B39, 0x95520D, 0x275AA8, 0x7642A5, 0x17678F, 0x525C69,
                           0x68717C, 0xBD4051, 0x367B42, 0x9F6215, 0x3869AC, 0x8B4EB3, 0x197A91, 0x444B56]
                    let hex = palette[max(0, index)]
                    return rgb(Int((hex >> 16) & 255), Int((hex >> 8) & 255), Int(hex & 255))
                }
            }
            if index < 232 {
                let n = index - 16
                let levels = [0, 95, 135, 175, 215, 255]
                return rgb(levels[n / 36], levels[(n / 6) % 6], levels[n % 6])
            }
            let grey = 8 + (index - 232) * 10
            return rgb(grey, grey, grey)
        }
    }
}
