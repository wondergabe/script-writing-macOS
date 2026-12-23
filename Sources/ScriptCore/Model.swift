import Foundation

public enum ElementKind: String, CaseIterable, Codable, Sendable {
    case sceneHeading, action, character, parenthetical, dialogue, transition, shot
    case centered, lyrics
    /// Outline and annotation paragraphs. They appear in the editor but never on the printed page.
    case section, synopsis, note, omitted
    case pageBreak

    public var isPrinted: Bool {
        switch self {
        case .section, .synopsis, .note, .omitted, .pageBreak: return false
        default: return true
        }
    }

    public var isUppercase: Bool {
        switch self {
        case .sceneHeading, .character, .transition, .shot: return true
        default: return false
        }
    }

    /// Paragraphs that continue a character's speech.
    public var continuesSpeech: Bool {
        self == .dialogue || self == .parenthetical || self == .lyrics
    }

    public var title: String {
        switch self {
        case .sceneHeading: return "Scene Heading"
        case .action: return "Action"
        case .character: return "Character"
        case .parenthetical: return "Parenthetical"
        case .dialogue: return "Dialogue"
        case .transition: return "Transition"
        case .shot: return "Shot"
        case .centered: return "Centered"
        case .lyrics: return "Lyrics"
        case .section: return "Section"
        case .synopsis: return "Synopsis"
        case .note: return "Note"
        case .omitted: return "Omitted Text"
        case .pageBreak: return "Page Break"
        }
    }
}

public struct TextStyle: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let bold = TextStyle(rawValue: 1)
    public static let italic = TextStyle(rawValue: 2)
    public static let underline = TextStyle(rawValue: 4)
}

public struct Run: Codable, Hashable, Sendable {
    public var text: String
    public var style: TextStyle
    public init(_ text: String, _ style: TextStyle = []) {
        self.text = text
        self.style = style
    }

    /// Joins neighbours with the same style and drops empty runs.
    public static func merged(_ runs: [Run]) -> [Run] {
        var out: [Run] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.style == run.style {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        return out
    }
}

/// One paragraph of a script. Line breaks inside a paragraph are "\n".
public struct Element: Codable, Hashable, Sendable {
    public var kind: ElementKind
    public var runs: [Run]
    /// On a character cue: this speech plays at the same time as the one before it.
    public var dual: Bool
    public var sceneNumber: String?
    /// Section depth, starting at 1.
    public var depth: Int

    public init(_ kind: ElementKind, _ text: String, dual: Bool = false, sceneNumber: String? = nil, depth: Int = 1) {
        self.init(kind, runs: text.isEmpty ? [] : [Run(text)], dual: dual, sceneNumber: sceneNumber, depth: depth)
    }

    public init(_ kind: ElementKind, runs: [Run], dual: Bool = false, sceneNumber: String? = nil, depth: Int = 1) {
        self.kind = kind
        self.runs = Run.merged(runs)
        self.dual = dual
        self.sceneNumber = sceneNumber
        self.depth = depth
    }

    public var text: String { runs.map(\.text).joined() }
}

public struct TitlePage: Codable, Hashable, Sendable {
    public struct Field: Codable, Hashable, Sendable {
        public var key: String
        public var value: String
        public init(_ key: String, _ value: String) { self.key = key; self.value = value }
    }

    public var fields: [Field] = []
    public init(_ fields: [Field] = []) { self.fields = fields }

    public var isEmpty: Bool { fields.allSatisfy { $0.value.isEmpty } }

    public subscript(key: String) -> String {
        get { fields.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value ?? "" }
        set {
            if let i = fields.firstIndex(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                if newValue.isEmpty { fields.remove(at: i) } else { fields[i].value = newValue }
            } else if !newValue.isEmpty {
                fields.append(Field(key, newValue))
            }
        }
    }

    /// The author, under whichever of the two standard keys the file uses.
    public var author: String {
        get { self["Author"].isEmpty ? self["Authors"] : self["Author"] }
        set { self[self["Authors"].isEmpty ? "Author" : "Authors"] = newValue }
    }
}

public struct Script: Codable, Hashable, Sendable {
    public var titlePage: TitlePage
    public var elements: [Element]
    public init(titlePage: TitlePage = TitlePage(), elements: [Element] = []) {
        self.titlePage = titlePage
        self.elements = elements
    }
}
