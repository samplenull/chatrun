import AppKit
import ChatRunCore

enum SyntaxPalette {
    static func color(_ kind: ShellHighlight.Kind) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            func rgb(_ hex: UInt32) -> NSColor {
                NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                        green: CGFloat((hex >> 8) & 255) / 255,
                        blue: CGFloat(hex & 255) / 255, alpha: 1)
            }
            #if !BASELINE_WORKSPACE
            if dark {
                switch kind {
                case .comment: return rgb(0x8FA5BA)
                case .string: return rgb(0xB7DDA1)
                case .variable, .number: return rgb(0xFFCC88)
                case .keyword, .op: return rgb(0xC3AEFF)
                case .command: return rgb(0x81DFCA)
                case .option: return rgb(0xA3C8FE)
                }
            }
            #endif
            switch kind {
            case .comment: return rgb(dark ? 0x929BAA : 0x68717C)
            case .string: return rgb(dark ? 0xA8D6A0 : 0x346B39)
            case .variable: return rgb(dark ? 0xE9C38B : 0x95520D)
            case .keyword: return rgb(dark ? 0xC5A9F5 : 0x7642A5)
            case .command: return rgb(dark ? 0x8BCBE8 : 0x17678F)
            case .option: return rgb(dark ? 0xBCC9E1 : 0x465C83)
            case .number: return rgb(dark ? 0xE9C38B : 0x95520D)
            case .op: return rgb(dark ? 0xC5A9F5 : 0x7642A5)
            }
        }
    }
}

enum StatusGlyph {
    // Single template image: the Dev mark occupies vertical, not horizontal space.
    static func image(dev: Bool, running: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let shift: CGFloat = dev ? 3 : 0
            let prompt = NSBezierPath()
            prompt.lineWidth = 1.8
            prompt.lineCapStyle = .round
            prompt.lineJoinStyle = .round
            prompt.move(to: NSPoint(x: 3, y: 13 + shift))
            prompt.line(to: NSPoint(x: 8, y: 9 + shift))
            prompt.line(to: NSPoint(x: 3, y: 5 + shift))
            if !running {
                prompt.move(to: NSPoint(x: 10.5, y: 5 + shift))
                prompt.line(to: NSPoint(x: 16, y: 5 + shift))
            }
            prompt.stroke()
            if running {
                NSColor.black.setFill()
                let play = NSBezierPath()
                play.move(to: NSPoint(x: 10.5, y: 3 + shift))
                play.line(to: NSPoint(x: 16.5, y: 8 + shift))
                play.line(to: NSPoint(x: 10.5, y: 13 + shift))
                play.close()
                play.fill()
            }
            if dev {
                let label = "DEV" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 5.8, weight: .bold),
                    .foregroundColor: NSColor.black
                ]
                let size = label.size(withAttributes: attrs)
                label.draw(at: NSPoint(x: (19 - size.width) / 2, y: -0.2), withAttributes: attrs)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = (dev ? "ChatRun Dev" : "ChatRun") + (running ? " Running" : "")
        return image
    }
}
