import AppKit
import ChatRunCore

enum OutputAppearance {
    // Keep generated line labels and omissions visually separate from the log.
    private static let annotations = try! NSRegularExpression(pattern:
        #"(?m)^(?:\[.*\]$|\d+(?:–\d+ ×\d+)?: )"#)

    static func compact(_ text: String, fontSize: CGFloat) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ])
        let range = NSRange(location: 0, length: result.length)
        for match in annotations.matches(in: text, range: range) {
            result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
        }
        return result
    }

    static func attributed(_ data: Data, truncated: Bool, fontSize: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        func append(_ text: String, color: NSColor, bold: Bool = false) {
            result.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: bold ? .semibold : .regular),
                .foregroundColor: color
            ]))
        }
        if truncated { append("[Earlier output omitted · full raw log saved]\n", color: .secondaryLabelColor) }
        for span in OutputText.spans(data) {
            append(span.text, color: span.color.map(ansi) ?? .labelColor, bold: span.bold)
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
