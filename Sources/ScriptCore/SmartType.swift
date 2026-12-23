import Foundation

/// Suggests what is likely to come next on a line, from what the script has done so far.
public struct SmartType: Sendable {
    public struct Suggestion: Equatable, Sendable {
        public var label: String
        /// Full replacement for the paragraph's text.
        public var text: String
        /// Whether accepting it completes the paragraph.
        public var finishes: Bool
        /// A word shown beside it, such as "New".
        public var detail = ""
        /// What is typed already stands on its own, so Return must leave it alone unless this is chosen on purpose.
        public var isHint = false
    }

    /// Everyone who has spoken, likeliest next speaker first, then people the action has introduced.
    public private(set) var speakers: [String] = []
    /// People who have spoken, most frequent first.
    public private(set) var characters: [String] = []
    /// Every place used, likeliest first.
    public private(set) var locations: [String] = []
    /// People the action has introduced who have not spoken yet.
    public private(set) var introduced: [String] = []
    /// Names in capitals that may be people but may also be sounds or props. Offered only once typing matches them.
    private var maybe: [String] = []
    private var settings: [String: Set<String>] = [:]
    /// Where the last scene was.
    private var previous: (place: String, setting: String)?
    private var times: [String] = []
    private var transitions: [String] = []
    private var shots: [String] = []
    private var asides: [String] = []
    private var extensions: [String: [String: Int]] = [:]

    static let intros = ["INT. ", "EXT. ", "INT./EXT. ", "EST. "]
    static let times = ["DAY", "NIGHT", "CONTINUOUS", "LATER", "MOMENTS LATER", "MORNING", "AFTERNOON", "EVENING", "DAWN", "DUSK", "SAME TIME"]
    static let extensions = ["(V.O.)", "(O.S.)", "(O.C.)", "(CONT'D)"]
    static let transitions = ["CUT TO:", "DISSOLVE TO:", "SMASH CUT TO:", "MATCH CUT TO:", "FADE OUT.", "FADE TO BLACK."]
    static let shots = ["CLOSE ON ", "ANGLE ON ", "INSERT ", "POV ", "BACK TO SCENE"]
    static let asides = ["beat", "pause", "whispering", "quietly", "laughing", "smiling", "sighs", "into phone", "off his look", "off her look",
                         "re: ", "continuing", "to himself", "to herself", "to themselves", "sarcastic", "then"]
    private static let titles: Set<String> = ["MR.", "MR", "MRS.", "MRS", "MS.", "MS", "DR.", "DR", "SGT.", "DET.", "LT.", "CAPT.", "PROF.", "REV.",
                                              "OFFICER", "DETECTIVE", "SERGEANT", "CAPTAIN", "AGENT", "FATHER", "SISTER", "AUNT", "UNCLE", "THE", "YOUNG", "OLD"]
    private static let notNames: Set<String> = ["INT", "EXT", "POV", "TV", "OK", "ID", "SUPER", "TITLE", "VFX", "SFX", "CGI", "CLOSE", "ANGLE", "CUT", "FADE",
                                                "INSERT", "CONTINUED", "MONTAGE", "FLASHBACK", "BACK", "END", "THE END", "USA", "NYC", "LA", "FBI", "CIA", "DNA",
                                                "INTERCUT", "ON", "WE", "HEAR", "SEE", "AND", "BEGIN", "SERIES", "OVER", "BLACK", "MUSIC"]

    public init() {}

    /// `skipping` is the paragraph being typed. It would otherwise suggest itself, and what is around it decides what is likely.
    public init(_ elements: [Element], skipping: Int? = nil) {
        let here = min(skipping ?? elements.count, elements.count)
        var names: [String: Int] = [:], places: [String: Double] = [:], used: [String: Double] = [:], cuts: [String: Int] = [:]
        var angles: [String: Int] = [:], said: [String: Int] = [:], proper: [String: Int] = [:]
        var people: [String] = [], perhaps: [String] = [], previousTime: String?, scene = 0
        for (i, e) in elements.enumerated() where i != skipping {
            switch e.kind {
            case .character:
                let name = Self.name(e.text)
                guard !name.isEmpty else { continue }
                names[name, default: 0] += 1
                if let open = e.text.firstIndex(of: "(") {
                    extensions[name, default: [:]][String(e.text[open...]).uppercased(), default: 0] += 1
                }
            case .sceneHeading:
                scene += 1
                guard let parts = Self.split(e.text), !parts.place.isEmpty else { continue }
                // Scenes nearby count for more than scenes long ago.
                places[parts.place, default: 0] += i < here ? pow(1.12, Double(scene)) : 0.5
                settings[parts.place, default: []].insert(Self.setting(parts.intro))
                if let time = parts.time, !time.isEmpty {
                    for key in used.keys { used[key]! *= 0.93 }
                    used[time, default: 0] += 1
                    if i < here { previousTime = time }
                }
                if i < here { previous = (parts.place, Self.setting(parts.intro)) }
            case .transition: cuts[e.text.uppercased(), default: 0] += 1
            case .shot: angles[e.text.uppercased(), default: 0] += 1
            case .parenthetical:
                let aside = e.text.trimmingCharacters(in: CharacterSet(charactersIn: "() ")).lowercased()
                if !aside.isEmpty, aside.count < 30 { said[aside, default: 0] += 1 }
            case .action where i < here:
                for found in Self.capitals(in: e.text) {
                    if found.isIntroduction { people = found.names + people } else { perhaps += found.names }
                }
                for word in Self.properNouns(in: e.text) { proper[word, default: 0] += 1 }
            default: break
            }
        }
        func ranked<N: Comparable>(_ d: [String: N]) -> [String] {
            d.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        }
        func unique(_ list: [String], without other: [String] = []) -> [String] {
            var seen = Set(other)
            return list.filter { seen.insert($0).inserted }
        }
        characters = ranked(names)
        // Once she speaks as NORA, "NORA VANCE" is the same person rather than someone new.
        let firstNames = Set(characters.map(Self.firstName))
        introduced = unique(people, without: characters).filter { !firstNames.contains(Self.firstName($0)) }
        maybe = unique(perhaps.reversed() + ranked(proper.filter { $0.value > 1 }), without: characters + introduced)
        locations = ranked(places)
        times = Self.likelyTimes(after: previousTime, used: used)
        transitions = unique(ranked(cuts) + Self.transitions)
        shots = unique(Self.shots + ranked(angles.filter { $0.value > 1 }))
        asides = unique(ranked(said) + Self.asides)
        speakers = rankSpeakers(elements, before: here, counts: names)
    }

    // MARK: Who speaks next

    public func nextSpeakers(_ elements: [Element], before index: Int) -> [String] {
        var counts: [String: Int] = [:]
        for name in characters { counts[name] = 1 }
        return rankSpeakers(elements, before: min(index, elements.count), counts: counts)
    }

    private func rankSpeakers(_ elements: [Element], before index: Int, counts: [String: Int]) -> [String] {
        let everyone = characters + introduced
        guard !everyone.isEmpty else { return [] }
        var start = index
        while start > 0, elements[start - 1].kind != .sceneHeading { start -= 1 }

        var order: [String] = []            // who has spoken in this scene, latest first
        var sinceSpeech = "", earlier = ""  // action after the last speech, and before it
        var lastSpeech = ""
        for e in elements[start..<index].reversed() {
            switch e.kind {
            case .character:
                let name = Self.name(e.text)
                if !name.isEmpty, !order.contains(name) { order.append(name) }
            case .action, .shot:
                if order.isEmpty, lastSpeech.isEmpty { sinceSpeech = e.text + " " + sinceSpeech } else { earlier = e.text + " " + earlier }
            case .dialogue, .parenthetical:
                if order.isEmpty { lastSpeech = e.text + " " + lastSpeech }
            default: break
            }
        }
        let interrupted = !sinceSpeech.trimmingCharacters(in: .whitespaces).isEmpty
        let recentAction = Words(sinceSpeech), sceneAction = Words(earlier), speech = Words(lastSpeech)
        let total = Double(max(counts.values.reduce(0, +), 1))

        var score: [String: Double] = [:]
        for (n, name) in everyone.enumerated() {
            var s = Double(counts[name] ?? 0) / total - Double(n) * 0.0001
            if let turn = order.firstIndex(of: name) {
                // People take turns, so the last speaker carries on only when action has come between.
                s += turn == 0 ? (interrupted ? 2.4 : 0.2) : 3.2 - Double(turn) * 0.5
            }
            if recentAction.mention(name) { s += order.first == name ? 0.8 : 1.2 }
            if sceneAction.mention(name) { s += order.contains(name) ? 0.2 : 1.2 }
            if speech.mention(name), order.first != name { s += 0.8 } // spoken to
            if counts[name] == nil, !recentAction.mention(name), !sceneAction.mention(name) { s -= 0.5 }
            score[name] = s
        }
        return everyone.sorted { score[$0]! > score[$1]! }
    }

    /// Text to look names up in, whole words only.
    private struct Words {
        let text: String
        init(_ s: String) {
            text = s.isEmpty ? "" : " " + s.uppercased().map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
                .split(separator: " ").joined(separator: " ") + " "
        }
        func mention(_ name: String) -> Bool {
            guard !text.isEmpty else { return false }
            let whole = Words(name).text
            if whole.count > 2, text.contains(whole) { return true }
            let parts = name.split(separator: " ").map(String.init).filter { !SmartType.titles.contains($0) }
            guard let main = parts.first, main.count > 2, parts.count < name.split(separator: " ").count || parts.count > 1 else { return false }
            return text.contains(Words(main).text)
        }
    }

    /// Runs of capitals inside ordinary action, which is how scripts introduce people: "NORA VANCE (60s) threads the film."
    static func capitals(in text: String) -> [(names: [String], isIntroduction: Bool)] {
        guard text.contains(where: \.isLowercase) else { return [] }
        var out: [(names: [String], isIntroduction: Bool)] = []
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < words.count {
            var run: [String] = [], after = ""
            while i < words.count {
                let word = words[i].trimmingCharacters(in: CharacterSet(charactersIn: "\"“”‘[*_-–—"))
                let isTitle = titles.contains(word)
                let core = isTitle ? word : word.trimmingCharacters(in: .punctuationCharacters)
                guard core.count > 1 || (!run.isEmpty && core.count == 1), core.allSatisfy({ $0.isUppercase || $0.isNumber || "'’.-#".contains($0) }),
                      core.contains(where: \.isLetter), !core.hasSuffix("'S"), !core.hasSuffix("’S") else { break }
                run.append(core)
                i += 1
                if !isTitle, word != core { after = String(word.last!); break }
            }
            guard !run.isEmpty else { i += 1; continue }
            let next = i < words.count ? words[i] : ""
            if run.allSatisfy({ notNames.contains($0) }) || run.count > 4 { continue }
            // An age or a description in brackets straight after is as good as a label.
            let lead = i - run.count > 0 ? words[i - run.count - 1] : ""
            let introduces = next.hasPrefix("(") || ([",", "."].contains(after) && next.first?.isNumber == true)
                || ((lead == "Meet" || lead.hasSuffix(":")) && [",", "."].contains(after))
            let whole = run.joined(separator: " ")
            var names = [whole]
            // "NORA VANCE" usually speaks as NORA. "MR. ALDER" and "YOUNG GIRL" keep both words.
            if run.count == 2, !titles.contains(run[0]), introduces { names = [run[0], whole] }
            out.append((names, introduces))
        }
        return out
    }

    /// Capitalized words inside a sentence, which are mostly names: "He hands it to Theo."
    static func properNouns(in text: String) -> [String] {
        var out: [String] = [], startsSentence = true
        for word in text.split(whereSeparator: \.isWhitespace) {
            let core = word.trimmingCharacters(in: .punctuationCharacters)
            if !startsSentence, core.count > 2, core.first!.isUppercase, core.dropFirst().allSatisfy(\.isLowercase) { out.append(core.uppercased()) }
            startsSentence = word.last.map { ".!?:-–—\"”".contains($0) } ?? true
        }
        return out
    }

    // MARK: Times of day

    /// The story usually stays in the same part of the day, so the last scene's time leads.
    private static func likelyTimes(after previous: String?, used: [String: Double]) -> [String] {
        let relative = ["CONTINUOUS", "LATER", "MOMENTS LATER", "SAME TIME", "SAME"]
        var out: [String] = []
        if let previous, !relative.contains(previous) {
            // A one-off such as "ANOTHER NIGHT" says it is night, but is not worth repeating itself.
            if times.contains(previous) || used[previous] ?? 0 > 1.5 { out.append(previous) }
            else if let part = ["NIGHT", "DAWN", "DUSK", "MORNING", "AFTERNOON", "EVENING", "DAY"].first(where: { previous.contains($0) }) { out.append(part) }
        }
        // Then the script's own habits, lately and often, ahead of the usual words.
        let habits = used.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        out += habits.filter { $0.value > 1.5 }.prefix(3).map(\.key)
        out += times + habits.map(\.key)
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func setting(_ intro: String) -> String {
        let i = intro.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return i.contains("/") ? "BOTH" : i
    }

    // MARK: What to offer

    /// What to offer on a line with nothing on it yet.
    public func openers(for kind: ElementKind, limit: Int = 7) -> [Suggestion] {
        switch kind {
        case .sceneHeading:
            return Self.intros.map { .init(label: $0.trimmingCharacters(in: .whitespaces), text: $0, finishes: false) }
        case .character: return speakers.prefix(limit).map(person)
        case .transition: return transitions.prefix(limit).map { .init(label: $0, text: $0, finishes: true) }
        case .shot: return shots.prefix(limit).map(shot)
        default: return []
        }
    }

    private func person(_ name: String) -> Suggestion {
        .init(label: name, text: name, finishes: true, detail: characters.contains(name) ? "" : "New")
    }

    private func shot(_ s: String) -> Suggestion {
        .init(label: s.trimmingCharacters(in: .whitespaces), text: s, finishes: !s.hasSuffix(" "))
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

    /// "NORA" for "NORA VANCE". Names that start with a title stay whole, because MR. ALDER and MR. BLACK are two people.
    private static func firstName(_ name: String) -> String {
        let first = name.prefix { $0 != " " }
        return titles.contains(String(first)) ? name : String(first)
    }

    /// Whether a name begins with what was typed, allowing for a title in front: "ALD" finds "MR. ALDER".
    private static func begins(_ name: String, _ typed: String) -> Bool {
        if name.hasPrefix(typed) { return true }
        guard let space = name.firstIndex(of: " "), titles.contains(String(name[..<space])) else { return false }
        return name[name.index(after: space)...].hasPrefix(typed)
    }

    public func suggestions(for kind: ElementKind, text raw: String, limit: Int = 7) -> [Suggestion] {
        let text = raw.uppercased()
        guard !text.isEmpty else { return [] }
        func match(_ options: [String], _ typed: String, _ make: (String) -> Suggestion) -> [Suggestion] {
            if options.contains(typed) { return [] }
            return options.filter { $0.hasPrefix(typed) }.prefix(limit).map(make)
        }
        switch kind {
        case .character: return Array(names(text).prefix(limit))
        case .sceneHeading: return Array(headings(text, limit).prefix(limit))
        case .transition: return match(transitions, text) { .init(label: $0, text: $0, finishes: true) }
        case .shot: return match(shots, text, shot)
        case .parenthetical:
            let typed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()")).lowercased()
            guard !typed.isEmpty else { return [] }
            var options = asides
            if "to ".hasPrefix(typed) || typed.hasPrefix("to ") {
                options = speakers.prefix(5).map { "to " + $0.capitalized } + options
            }
            if options.contains(where: { $0.lowercased() == typed }) { return [] }
            return options.filter { $0.lowercased().hasPrefix(typed) }.prefix(4).map { .init(label: $0, text: "(\($0))", finishes: true, isHint: true) }
        default: return []
        }
    }

    private func names(_ text: String) -> [Suggestion] {
        if let open = text.firstIndex(of: "(") {
            let base = text[..<open].trimmingCharacters(in: .whitespaces), typed = String(text[open...])
            let options = Self.sorted(Self.extensions, by: extensions[base])
            if options.contains(typed) { return [] }
            return options.filter { $0.hasPrefix(typed) }.map { .init(label: $0, text: "\(base) \($0)", finishes: true) }
        }
        let all = speakers + maybe, typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return [] }
        let known = all.contains(typed)
        var found = all.filter { $0 != typed && Self.begins($0, text) }.map(person)
        if known {
            // A complete name. Longer names and (V.O.) are there to pick, but Return keeps what was typed.
            if text.hasSuffix(" ") {
                found += Self.sorted(Self.extensions.dropLast(), by: extensions[typed]).map { .init(label: $0, text: "\(typed) \($0)", finishes: true) }
            }
            for i in found.indices { found[i].isHint = true }
            return found
        }
        if !found.isEmpty, typed.count > 1 {
            let new = Suggestion(label: typed, text: typed, finishes: true, detail: "New")
            found = Self.isWhole(typed, in: found[0].label) ? [new] + found.prefix(6) : found.prefix(6) + [new]
        }
        return found
    }

    /// "CABIN" is a whole word of "CABIN BEDROOM", so it is probably a place of its own. "CAB" is not.
    private static func isWhole(_ typed: String, in name: String) -> Bool {
        name.hasPrefix(typed) && !(name.dropFirst(typed.count).first?.isLetter ?? true)
    }

    private static func sorted(_ options: some Sequence<String>, by uses: [String: Int]?) -> [String] {
        let options = Array(options)
        return options.enumerated().sorted { (uses?[$1.element] ?? 0, $0.offset) < (uses?[$0.element] ?? 0, $1.offset) }.map(\.element)
    }

    private func headings(_ text: String, _ limit: Int) -> [Suggestion] {
        guard let space = text.firstIndex(of: " "), Fountain.isSceneHeading(text) else {
            return Self.intros.filter { $0.hasPrefix(text) && $0 != text }.map {
                .init(label: $0.trimmingCharacters(in: .whitespaces), text: $0, finishes: false)
            }
        }
        let intro = String(text[...space]), rest = String(text[text.index(after: space)...])
        func place(_ p: String) -> Suggestion { .init(label: p, text: "\(intro)\(p) - ", finishes: false) }
        func time(_ t: String, at p: String) -> Suggestion { .init(label: t, text: "\(intro)\(p) - \(t)", finishes: true) }

        // Changing between INT. and EXT. usually means walking in or out of the same place. After that come the places
        // that have been used with this INT. or EXT.
        let setting = Self.setting(intro)
        var fits = locations.filter { settings[$0]?.contains(setting) ?? false }
        if let previous, previous.setting != setting { fits = [previous.place] + fits.filter { $0 != previous.place } }
        let ordered = fits + locations.filter { !fits.contains($0) }
        let typed = rest.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty { return ordered.prefix(limit).map(place) }

        let isKnown = locations.contains(typed)
        let longer = ordered.filter { $0 != typed && $0.hasPrefix(rest) }.prefix(limit).map(place)
        if let dash = rest.range(of: " - ", options: .backwards) {
            let base = rest[..<dash.lowerBound].trimmingCharacters(in: .whitespaces), partial = String(rest[dash.upperBound...])
            if times.contains(partial) { return [] }
            let endings = times.filter { $0.hasPrefix(partial) }.map { time($0, at: base) }
            // "THEATER - " can go on to a time or to a room that has been used before.
            return locations.contains(base) || longer.isEmpty ? Array((Array(endings.prefix(limit - min(longer.count, 2))) + longer).prefix(limit)) : longer + endings
        }
        if isKnown {
            return Array(longer.prefix(2)).isEmpty || rest.hasSuffix(" ") ? times.prefix(limit).map { time($0, at: typed) } : times.prefix(limit - 2).map { time($0, at: typed) } + longer.prefix(2)
        }
        if rest.hasSuffix(" ") {
            return Array(longer.prefix(4)) + times.prefix(max(0, limit - min(longer.count, 4))).map { time($0, at: typed) }
        }
        if !longer.isEmpty {
            guard typed.count > 1 else { return longer }
            var new = place(typed)
            new.detail = "New"
            return Self.isWhole(typed, in: longer[0].label) ? [new] + longer.prefix(limit - 1) : longer.prefix(limit - 1) + [new]
        }
        // A word from the middle of a place: "BOOTH" finds "THEATER - PROJECTION BOOTH".
        guard typed.count > 1 else { return [] }
        return ordered.filter { $0.contains(" " + typed) }.prefix(4).map {
            var s = place($0)
            s.isHint = true
            return s
        }
    }
}
