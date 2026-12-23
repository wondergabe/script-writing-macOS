import Foundation

/// Suggests names, places and times that the script already uses.
public struct SmartType: Sendable {
    public struct Suggestion: Equatable, Sendable {
        public var label: String
        /// Full replacement for the paragraph's text.
        public var text: String
        /// Whether accepting it completes the paragraph.
        public var finishes: Bool
    }

    public private(set) var characters: [String] = []
    public private(set) var locations: [String] = []

    static let intros = ["INT. ", "EXT. ", "INT./EXT. ", "EST. "]
    static let times = ["DAY", "NIGHT", "MORNING", "AFTERNOON", "EVENING", "DAWN", "DUSK", "LATER", "MOMENTS LATER", "CONTINUOUS"]
    static let extensions = ["(V.O.)", "(O.S.)", "(O.C.)", "(CONT'D)"]
    static let transitions = ["CUT TO:", "DISSOLVE TO:", "SMASH CUT TO:", "MATCH CUT TO:", "FADE OUT.", "FADE TO BLACK."]

    public init() {}

    /// `skipping` leaves out the paragraph being typed, which would otherwise suggest itself.
    public init(_ elements: [Element], skipping: Int? = nil) {
        var names: [String: Int] = [:], places: [String: Int] = [:]
        for (i, e) in elements.enumerated() where i != skipping {
            if e.kind == .character {
                let name = Self.name(e.text)
                if !name.isEmpty { names[name, default: 0] += 1 }
            } else if e.kind == .sceneHeading, let parts = Self.split(e.text), !parts.place.isEmpty {
                places[parts.place, default: 0] += 1
            }
        }
        func ranked(_ d: [String: Int]) -> [String] {
            d.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        }
        characters = ranked(names)
        locations = ranked(places)
    }

    /// Who is likely to speak next: whoever the last speaker was talking to, then the rest of the scene.
    public func nextSpeakers(_ elements: [Element], before index: Int) -> [String] {
        var recent: [String] = []
        for e in elements[..<min(index, elements.count)].reversed() {
            if e.kind == .sceneHeading { break }
            let name = e.kind == .character ? Self.name(e.text) : ""
            if !name.isEmpty, !recent.contains(name) { recent.append(name) }
        }
        if recent.count >= 2 { recent.swapAt(0, 1) }
        return recent + characters.filter { !recent.contains($0) }
    }

    /// What to offer on a line with nothing on it yet.
    public func openers(for kind: ElementKind, speakers: [String], limit: Int = 7) -> [Suggestion] {
        switch kind {
        case .sceneHeading:
            return Self.intros.map { .init(label: $0.trimmingCharacters(in: .whitespaces), text: $0, finishes: false) }
        case .character: return speakers.prefix(limit).map { .init(label: $0, text: $0, finishes: true) }
        case .transition: return Self.transitions.map { .init(label: $0, text: $0, finishes: true) }
        default: return []
        }
    }

    /// The cue without extensions such as (V.O.).
    public static func name(_ cue: String) -> String {
        (cue.components(separatedBy: "(").first ?? cue).trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// Splits "INT. KITCHEN - DAY" into its parts.
    public static func split(_ heading: String) -> (intro: String, place: String, time: String?)? {
        let text = heading.uppercased()
        guard Fountain.isSceneHeading(text), let space = text.firstIndex(of: " ") else { return nil }
        let intro = String(text[...space])
        let rest = String(text[text.index(after: space)...])
        if let dash = rest.range(of: " - ", options: .backwards) {
            return (intro, rest[..<dash.lowerBound].trimmingCharacters(in: .whitespaces), String(rest[dash.upperBound...]))
        }
        return (intro, rest.trimmingCharacters(in: .whitespaces), nil)
    }

    public func suggestions(for kind: ElementKind, text raw: String, limit: Int = 7) -> [Suggestion] {
        let text = raw.uppercased()
        guard !text.isEmpty else { return [] }
        func match(_ options: [String], _ typed: String, _ make: (String) -> Suggestion) -> [Suggestion] {
            if options.contains(typed) { return [] }
            return options.filter { $0.hasPrefix(typed) }.prefix(limit).map(make)
        }
        switch kind {
        case .character:
            if let open = text.firstIndex(of: "(") {
                let base = text[..<open].trimmingCharacters(in: .whitespaces)
                return match(Self.extensions, String(text[open...])) { .init(label: $0, text: "\(base) \($0)", finishes: true) }
            }
            return match(characters, text) { .init(label: $0, text: $0, finishes: true) }
        case .sceneHeading:
            guard let parts = Self.split(text) else {
                return match(Self.intros, text) {
                    .init(label: $0.trimmingCharacters(in: .whitespaces), text: $0, finishes: false)
                }
            }
            if let time = parts.time {
                return match(Self.times, time) { .init(label: $0, text: "\(parts.intro)\(parts.place) - \($0)", finishes: true) }
            }
            guard !parts.place.isEmpty else { return [] }
            // A space after the place could mean a longer name or the time of day, so offer both.
            let typed = text.hasSuffix(" ") ? parts.place + " " : parts.place
            let places = match(locations, typed) { .init(label: $0, text: "\(parts.intro)\($0) - ", finishes: false) }
            guard text.hasSuffix(" ") || locations.contains(parts.place) else { return places }
            return places + Self.times.prefix(max(0, limit - places.count)).map {
                .init(label: $0, text: "\(parts.intro)\(parts.place) - \($0)", finishes: true)
            }
        case .transition:
            return match(Self.transitions, text) { .init(label: $0, text: $0, finishes: true) }
        default:
            return []
        }
    }
}
