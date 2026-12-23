import Foundation

public struct ScriptStatistics: Sendable {
    public struct Speaker: Identifiable, Sendable {
        public var id: String { name }
        public var name: String
        public var speeches = 0
        public var words = 0
        public var scenes = 0
    }

    public var pages = 0
    public var scenes = 0
    public var interior = 0
    public var exterior = 0
    public var words = 0
    public var dialogueWords = 0
    public var speakers: [Speaker] = []

    public static func wordCount(_ s: String) -> Int {
        s.split { $0.isWhitespace || $0 == "\u{2028}" }.count
    }

    public init(_ elements: [Element], pages: Int) {
        self.pages = pages
        var table: [String: Speaker] = [:]
        var lastScene: [String: Int] = [:]
        var current: String?
        for e in elements where e.kind.isPrinted {
            let count = Self.wordCount(InlineNotes.strip(e.runs).map(\.text).joined())
            words += count
            switch e.kind {
            case .sceneHeading:
                scenes += 1
                let intro = SmartType.split(e.text)?.intro ?? ""
                if intro.contains("INT") || intro.hasPrefix("I/") { interior += 1 }
                if intro.contains("EXT") || intro.contains("/E") { exterior += 1 }
                current = nil
            case .character:
                let name = SmartType.name(e.text)
                guard !name.isEmpty else { current = nil; continue }
                current = name
                var s = table[name] ?? Speaker(name: name)
                s.speeches += 1
                if lastScene[name] != scenes { s.scenes += 1; lastScene[name] = scenes }
                table[name] = s
            case .dialogue, .lyrics:
                dialogueWords += count
                if let current { table[current]?.words += count }
            case .parenthetical: break
            default: current = nil
            }
        }
        speakers = table.values.sorted { ($1.words, $0.name) < ($0.words, $1.name) }
    }
}
