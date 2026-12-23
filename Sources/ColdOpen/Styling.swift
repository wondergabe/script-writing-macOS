import AppKit
import ScriptCore

/// What a paragraph is, stored on its characters so that it travels with the text through edits and undo.
final class ParagraphMeta: NSObject {
    let kind: ElementKind
    let dual: Bool
    let sceneNumber: String?
    let depth: Int
    /// The text as typed before it was put in capitals, so that switching back restores it.
    let original: String?

    init(_ kind: ElementKind, dual: Bool = false, sceneNumber: String? = nil, depth: Int = 1, original: String? = nil) {
        self.kind = kind
        self.dual = kind == .character && dual
        self.sceneNumber = kind == .sceneHeading ? sceneNumber : nil
        self.depth = depth
        self.original = original
    }

    convenience init(_ e: Element) {
        self.init(e.kind, dual: e.dual, sceneNumber: e.sceneNumber, depth: e.depth)
    }

    convenience init(_ line: LineMeta) {
        self.init(line.kind, dual: line.dual, sceneNumber: line.number, depth: line.depth)
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? ParagraphMeta else { return false }
        return kind == o.kind && dual == o.dual && sceneNumber == o.sceneNumber && depth == o.depth && original == o.original
    }

    override var hash: Int { kind.hashValue }
}

extension LineMeta {
    init(_ m: ParagraphMeta) {
        self.init(m.kind)
        dual = m.dual
        number = m.sceneNumber
        depth = m.depth
    }
}

extension NSAttributedString.Key {
    static let paragraphMeta = NSAttributedString.Key("ColdOpen.paragraphMeta")
}

enum Styling {
    private static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    static let desk = dynamic(NSColor(white: 0.945, alpha: 1), NSColor(white: 0.105, alpha: 1))
    static let paper = dynamic(.white, NSColor(white: 0.165, alpha: 1))
    static let paperEdge = dynamic(NSColor(white: 0, alpha: 0.10), NSColor(white: 1, alpha: 0.09))
    static let ink = dynamic(NSColor(white: 0.08, alpha: 1), NSColor(white: 0.90, alpha: 1))
    static let faint = dynamic(NSColor(white: 0.48, alpha: 1), NSColor(white: 0.58, alpha: 1))
    static let outline = dynamic(NSColor(red: 0.12, green: 0.38, blue: 0.62, alpha: 1), NSColor(red: 0.50, green: 0.75, blue: 0.98, alpha: 1))
    static let noteInk = dynamic(NSColor(red: 0.45, green: 0.33, blue: 0.02, alpha: 1), NSColor(red: 0.95, green: 0.82, blue: 0.48, alpha: 1))
    static let noteFill = dynamic(NSColor(red: 1.0, green: 0.95, blue: 0.75, alpha: 1), NSColor(red: 0.27, green: 0.23, blue: 0.11, alpha: 1))

    private static let fonts: [NSFont] = (0..<4).map { n in
        let name = ["Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"][n]
        return NSFont(name: name, size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: n % 2 == 1 ? .bold : .regular)
    }

    static func font(_ style: TextStyle) -> NSFont { fonts[style.rawValue & 3] }

    static func style(of attributes: [NSAttributedString.Key: Any]) -> TextStyle {
        var style: TextStyle = []
        if let font = attributes[.font] as? NSFont {
            let traits = font.fontDescriptor.symbolicTraits
            if traits.contains(.bold) { style.insert(.bold) }
            if traits.contains(.italic) { style.insert(.italic) }
        }
        if let line = attributes[.underlineStyle] as? Int, line != 0 { style.insert(.underline) }
        return style
    }

    private static let paragraphStyles: [ElementKind: NSParagraphStyle] = Dictionary(
        uniqueKeysWithValues: ElementKind.allCases.map { kind in
            let m = Metrics.of(kind)
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = Metrics.lineHeight
            p.maximumLineHeight = Metrics.lineHeight
            p.firstLineHeadIndent = m.left
            p.headIndent = m.left
            // Two points of slack: Courier's advance is a hair wider than 7.2.
            p.tailIndent = m.left + Double(m.width) * Metrics.charWidth + 2
            p.alignment = m.align == .right ? .right : m.align == .center ? .center : .left
            p.lineBreakMode = .byWordWrapping
            p.tabStops = []
            return (kind, p)
        })

    static func color(_ kind: ElementKind) -> NSColor {
        switch kind {
        case .section, .synopsis: return outline
        case .note: return noteInk
        case .omitted, .pageBreak: return faint
        default: return ink
        }
    }

    /// Attributes that belong to the whole paragraph.
    static func paragraph(_ meta: ParagraphMeta) -> [NSAttributedString.Key: Any] {
        [.paragraphMeta: meta, .paragraphStyle: paragraphStyles[meta.kind]!, .foregroundColor: color(meta.kind)]
    }

    static func attributes(_ meta: ParagraphMeta, _ style: TextStyle = []) -> [NSAttributedString.Key: Any] {
        var a = paragraph(meta)
        a[.font] = font(style)
        if style.contains(.underline) { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }

    static func attributed(_ runs: [Run], _ meta: ParagraphMeta) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for run in runs {
            // Any of these inside a paragraph would split it in two.
            let text = ["\r\n", "\n", "\r", "\u{2029}", "\u{85}"].reduce(run.text) { $0.replacingOccurrences(of: $1, with: "\u{2028}") }
            out.append(NSAttributedString(string: text, attributes: attributes(meta, run.style)))
        }
        return out
    }

    /// Paragraphs separated by "\n", without one at the end.
    static func attributed(_ elements: [Element]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for (i, e) in elements.enumerated() {
            let meta = ParagraphMeta(e)
            out.append(attributed(e.runs, meta))
            if i + 1 < elements.count { out.append(NSAttributedString(string: "\n", attributes: attributes(meta))) }
        }
        return out
    }

    static func runs(_ s: NSAttributedString, _ range: NSRange) -> [Run] {
        guard range.length > 0 else { return [] }
        var out: [Run] = []
        s.enumerateAttributes(in: range) { attributes, r, _ in
            let text = (s.string as NSString).substring(with: r).replacingOccurrences(of: "\u{2028}", with: "\n")
            out.append(Run(text, style(of: attributes)))
        }
        return Run.merged(out)
    }

    static func meta(_ s: NSAttributedString, at location: Int) -> ParagraphMeta {
        guard location < s.length else { return ParagraphMeta(.action) }
        return s.attribute(.paragraphMeta, at: location, effectiveRange: nil) as? ParagraphMeta ?? ParagraphMeta(.action)
    }

    /// Reads paragraphs back out of the text. `starts` holds where each one begins.
    static func elements(_ s: NSAttributedString, in range: NSRange? = nil) -> (elements: [Element], starts: [Int]) {
        let string = s.string as NSString
        let limit = range ?? NSRange(location: 0, length: string.length)
        var elements: [Element] = [], starts: [Int] = []
        var at = limit.location
        while at < NSMaxRange(limit) {
            let whole = string.paragraphRange(for: NSRange(location: at, length: 0))
            let part = NSIntersectionRange(whole, limit)
            var text = part
            if text.length > 0, string.character(at: NSMaxRange(text) - 1) == 10 { text.length -= 1 }
            let m = meta(s, at: whole.location)
            elements.append(Element(m.kind, runs: runs(s, text), dual: m.dual, sceneNumber: m.sceneNumber, depth: m.depth))
            starts.append(part.location)
            at = NSMaxRange(whole)
        }
        return (elements, starts)
    }
}
