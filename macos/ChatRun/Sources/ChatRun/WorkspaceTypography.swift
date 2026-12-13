import AppKit

/// One persisted typography configuration shared by both workspace panes.
struct WorkspaceTypography {
    static let system = ""
    static let sizes = [12, 13, 14, 15, 16, 18, 20, 22, 24]
    static let spacings = [100, 105, 110, 115, 120, 125, 130, 140]
    static let trackingValues: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
    var face = ""
    var size = 15
    var spacing = 100
    var tracking: CGFloat = 0
    var ligatures = false

    init(defaults: UserDefaults = .standard) {
        face = defaults.string(forKey: "editorFontFace") ?? Self.system
        let storedSize = defaults.integer(forKey: "editorFontSize")
        if Self.sizes.contains(storedSize) { size = storedSize }
        let storedSpacing = defaults.integer(forKey: "editorLineSpacing")
        if Self.spacings.contains(storedSpacing) { spacing = storedSpacing }
        let storedTracking = CGFloat(defaults.double(forKey: "editorTracking"))
        if Self.trackingValues.contains(storedTracking) { tracking = storedTracking }
        ligatures = defaults.object(forKey: "editorLigatures") as? Bool ?? false
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(face, forKey: "editorFontFace")
        defaults.set(size, forKey: "editorFontSize")
        defaults.set(spacing, forKey: "editorLineSpacing")
        defaults.set(Double(tracking), forKey: "editorTracking")
        defaults.set(ligatures, forKey: "editorLigatures")
    }

    struct Face {
        let name: String
        let family: String
        let style: String
    }

    static func installedFaces() -> [Face] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }.flatMap { family -> [Face] in
            guard let members = manager.availableMembers(ofFontFamily: family) else { return [] }
            return members.compactMap { member in
                guard member.count >= 2, let name = member[0] as? String,
                      let style = member[1] as? String,
                      let font = NSFont(name: name, size: 15),
                      font.isFixedPitch else { return nil }
                return Face(name: name, family: family, style: style)
            }
        }
    }

    static func victorPreset(in faces: [Face]) -> Face? {
        func normalized(_ value: String) -> String {
            value.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let candidates = faces.filter {
            let family = normalized($0.family)
            let style = normalized($0.style)
            return family.contains("victormono") && style == "semibold"
        }
        return candidates.first { normalized($0.family) == "victormononerdfontmono" }
            ?? candidates.first { normalized($0.family).hasSuffix("mono") && normalized($0.family).contains("nerdfont") }
            ?? candidates.first
    }

    var font: NSFont {
        if !face.isEmpty, let installed = NSFont(name: face, size: CGFloat(size)) { return installed }
        return .monospacedSystemFont(ofSize: CGFloat(size), weight: .regular)
    }

    var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = CGFloat(spacing) / 100
        return style.copy() as! NSParagraphStyle
    }

    func attributes(bold: Bool = false) -> [NSAttributedString.Key: Any] {
        let regular = font
        let selected = bold ? NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask) : regular
        var result: [NSAttributedString.Key: Any] = [
            .font: selected,
            .paragraphStyle: paragraph,
            .ligature: ligatures ? 1 : 0
        ]
        if tracking != 0 { result[.kern] = tracking }
        return result
    }

    func apply(to view: NSTextView) {
        let attrs = attributes()
        view.font = font
        view.defaultParagraphStyle = paragraph
        if let storage = view.textStorage, storage.length > 0 {
            let range = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.removeAttribute(.kern, range: range)
            storage.addAttributes(attrs, range: range)
            storage.endEditing()
        }
        var typing = view.typingAttributes
        typing.removeValue(forKey: .kern)
        typing.merge(attrs) { _, new in new }
        view.typingAttributes = typing
    }
}
