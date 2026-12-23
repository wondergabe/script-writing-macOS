import Foundation

/// One thing the format check looks for. The raw value is saved when a writer turns a check off.
public enum FormatRule: String, CaseIterable, Codable, Sendable {
    // Mistakes: a reader or another program would trip over these.
    case headingAsAction, dialogueAsAction, characterAsAction, asideAsAction, transitionAsAction
    case capitals, headingPunctuation, headingIntro, headingPlace, headingTime, emptyScene, sceneNumber
    case cuePunctuation, silentCharacter, orphanDialogue, dualDialogue
    case parentheses, asideInDialogue, extensionAsAside, transitionPunctuation, transitionAtStart
    case emptyLine, spacing, openNote, pageBreak
    // Suggestions: usually wrong, but a writer may mean them.
    case characterName, placeName, sameSpeaker, continued, introduction, longName
    case trailingAside, longAside, asideStyle, sceneOpening, transitionPlace, longAction, endPunctuation, sentenceStart

    public var isSuggestion: Bool {
        switch self {
        case .characterName, .placeName, .sameSpeaker, .continued, .introduction, .longName, .trailingAside, .longAside, .asideStyle,
             .sceneOpening, .transitionPlace, .longAction, .endPunctuation, .sentenceStart: return true
        default: return false
        }
    }

    public var title: String {
        switch self {
        case .headingAsAction: return "Scene heading in the wrong style"
        case .dialogueAsAction: return "Dialogue written as action"
        case .characterAsAction: return "Character name written as action"
        case .asideAsAction: return "Parenthetical written as action"
        case .transitionAsAction: return "Transition written as action"
        case .capitals: return "Not in capitals"
        case .headingPunctuation: return "Scene heading punctuation"
        case .headingIntro: return "Scene heading without INT. or EXT."
        case .headingPlace: return "Scene heading without a place"
        case .headingTime: return "Scene heading without a time of day"
        case .emptyScene: return "Scene with nothing in it"
        case .sceneNumber: return "Scene number"
        case .cuePunctuation: return "Character name punctuation"
        case .silentCharacter: return "Character with nothing to say"
        case .orphanDialogue: return "Dialogue with no character above it"
        case .dualDialogue: return "Dual dialogue with only one speaker"
        case .parentheses: return "Parenthetical punctuation"
        case .asideInDialogue: return "Parenthetical inside dialogue"
        case .extensionAsAside: return "Extension below the name"
        case .transitionPunctuation: return "Transition punctuation"
        case .transitionAtStart: return "FADE IN: on the right"
        case .emptyLine: return "Empty line"
        case .spacing: return "Stray spaces"
        case .openNote: return "Note that is never closed"
        case .pageBreak: return "Page break with nothing after it"
        case .characterName: return "Two spellings of a name"
        case .placeName: return "Two spellings of a place"
        case .sameSpeaker: return "Same speaker twice in a row"
        case .continued: return "Missing (CONT’D)"
        case .introduction: return "First appearance not in capitals"
        case .longName: return "Very long character name"
        case .trailingAside: return "Parenthetical after the speech"
        case .longAside: return "Long parenthetical"
        case .asideStyle: return "Parenthetical style"
        case .sceneOpening: return "Scene opens on dialogue"
        case .transitionPlace: return "Transition in the middle of a scene"
        case .longAction: return "Long block of action"
        case .endPunctuation: return "No punctuation at the end"
        case .sentenceStart: return "Starts with a small letter"
        }
    }

    /// Why it matters, in a sentence.
    public var reason: String {
        switch self {
        case .headingAsAction: return "Only a real scene heading is counted, numbered and listed as a scene."
        case .dialogueAsAction, .characterAsAction: return "Dialogue sits in its own column, under the name of whoever speaks."
        case .asideAsAction: return "How a line is said goes in brackets, between the name and the dialogue."
        case .transitionAsAction, .transitionPunctuation: return "Transitions are in capitals, on the right, and most end with a colon."
        case .capitals: return "Scene headings, character names, transitions and shots are in capitals."
        case .headingPunctuation: return "The standard form is INT. PLACE - TIME."
        case .headingIntro: return "INT. or EXT. says whether a scene is inside or outside. Your other headings have it."
        case .headingPlace: return "A scene heading says where the scene happens."
        case .headingTime: return "Your other headings say when the scene happens."
        case .emptyScene: return "A heading is followed by at least a line of action."
        case .sceneNumber: return "Each scene in a numbered script has a number of its own."
        case .cuePunctuation: return "The standard forms are (V.O.), (O.S.), (O.C.) and (CONT’D), with no colon after the name."
        case .silentCharacter: return "A character name is followed by dialogue."
        case .orphanDialogue: return "Dialogue needs the name of whoever says it."
        case .dualDialogue: return "Dual dialogue sits beside the speech before it, and there isn’t one."
        case .parentheses: return "A parenthetical is in one pair of brackets, with no period."
        case .asideInDialogue: return "How a line is said goes on a line of its own above it."
        case .extensionAsAside: return "(V.O.) and (O.S.) go beside the name, not under it."
        case .transitionAtStart: return "FADE IN: is the one transition that sits on the left."
        case .emptyLine: return "Spacing between paragraphs is already built in."
        case .spacing: return "The page sets its own margins, so extra spaces throw the lines off."
        case .openNote: return "A note opens with [[ and closes with ]]. Without both, it will print."
        case .pageBreak: return "It would print a blank page."
        case .characterName: return "Two spellings count as two people in reports and suggestions."
        case .placeName: return "Two spellings count as two locations when a script is scheduled."
        case .sameSpeaker: return "With nothing in between, this is one speech and needs only one name."
        case .continued: return "You usually add (CONT’D) when someone carries on after action."
        case .introduction: return "A speaking character’s name is in capitals the first time we see them."
        case .longName: return "This is long for a name. It may have been meant as action."
        case .trailingAside: return "A parenthetical goes before the words it describes. After them, it’s usually action."
        case .longAside: return "Parentheticals are a few words. Anything longer reads better as action."
        case .asideStyle: return "Parentheticals usually start with a small letter."
        case .sceneOpening: return "A line of action usually sets the scene before anyone speaks."
        case .transitionPlace: return "A transition usually comes just before a new scene."
        case .longAction: return "Readers skim long blocks. Most scripts keep them to four or five lines."
        case .endPunctuation: return "Your other paragraphs end with punctuation."
        case .sentenceStart: return "Your other paragraphs start with a capital."
        }
    }
}

/// Something on the page that isn't in standard screenplay format.
public struct FormatIssue: Identifiable, Hashable, Sendable {
    public var id: String { "\(elements.lowerBound) \(rule.rawValue)" }
    public var rule: FormatRule
    public var elements: Range<Int>
    public var title: String
    /// The text it is about.
    public var excerpt: String
    /// What to put there instead, and a button name for it. Nil when only the writer can say.
    public var fix: [Element]?
    public var action = ""
    /// Whether the fix is safe to apply along with all the others.
    public var isCertain = true
    public var isSuggestion: Bool { rule.isSuggestion }
}

public enum FormatCheck {
    private static let times: Set<String> = Set(SmartType.times + ["SAME", "NOON", "MIDNIGHT", "SUNRISE", "SUNSET", "CONT'D"])
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", ":", ";", "-", "–", "—", ",", "\"", "”", "'", "’", ")", "]", "*"]
    private static let knownTransitions: Set<String> = ["CUT TO:", "DISSOLVE TO:", "SMASH CUT TO:", "MATCH CUT TO:", "JUMP CUT TO:", "HARD CUT TO:", "FADE TO:",
                                                        "FADE OUT.", "FADE TO BLACK.", "CUT TO BLACK."]

    // MARK: Text helpers

    private static func replace(_ s: String, _ pattern: String, _ with: String) -> String {
        s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    /// The same paragraph with different words, keeping bold and italics where the change is within one style.
    private static func map(_ e: Element, _ change: (String) -> String) -> Element {
        var new = e
        new.runs = Run.merged(e.runs.map { Run(change($0.text), $0.style) })
        return new
    }

    private static func with(_ e: Element, _ text: String) -> Element {
        var new = e
        new.runs = [Run(text, e.runs.first?.style ?? [])]
        return new
    }

    private static func tidySpaces(_ e: Element) -> Element {
        var new = map(e) { text in
            // Two spaces after a sentence are an old typing habit, not a slip.
            var s = replace(text, #"(?<=[^\s.!?:"”’')])[ \t]{2,}(?=\S)"#, " ")
            s = replace(s, #"(?<=\S)[ \t]+,(?=\s|$)"#, ",")
            return replace(s, #"[ \t]+(?=\n)"#, "")
        }
        if let first = new.runs.first { new.runs[0].text = String(first.text.drop { $0 == " " || $0 == "\t" }) }
        if let last = new.runs.last {
            var s = last.text
            while let c = s.last, c == " " || c == "\t" { s.removeLast() }
            new.runs[new.runs.count - 1].text = s
        }
        new.runs = Run.merged(new.runs)
        return new
    }

    private static func heading(_ text: String) -> String {
        var s = Loose.heading(text)
        s = replace(s, #"^(INT|EXT)\.? ?/ ?(INT|EXT)\.? +"#, "$1./$2. ")
        s = replace(s, #"^EXT\./INT\. "#, "INT./EXT. ")
        s = replace(s, #"^(INT|EXT|EST)\.(?=[^\s./])"#, "$1. ")
        s = replace(s, #"\s{2,}"#, " ")
        if let r = s.range(of: #" *[-–—,]+ *(?=[^-–—,]*$)"#, options: .regularExpression) {
            var time = String(s[r.upperBound...])
            if time.hasSuffix("."), times.contains(String(time.dropLast())) { time.removeLast() }
            if times.contains(time) { s = s[..<r.lowerBound] + " - " + time }
        }
        return s
    }

    /// Capitals, allowing for the small letter in McCLANE.
    private static func isCapitals(_ s: String) -> Bool {
        let bare = replace(s, #"\b(Mc|Mac|De|Di|La|Le|Van|O)(?=[A-Z])"#, "")
        return bare == bare.uppercased()
    }

    private static func cue(_ text: String) -> String {
        var s = replace(text.trimmingCharacters(in: .whitespaces), #"\s*:$"#, "")
        if s.contains("("), !s.contains(")") { s += ")" }
        s = replace(s, #"(?<=[^\s(])\("#, " (")
        for (pattern, right) in [(#"V\.?\s?O\.?"#, "V.O."), (#"O\.?\s?S\.?"#, "O.S."), (#"O\.?\s?C\.?"#, "O.C."), (#"CONT['’]?D?\.?|CONTINUED|CONTINUING"#, "CONT'D")] {
            s = s.replacingOccurrences(of: #"\(\s*("# + pattern + #")\s*\)"#, with: "(\(right))", options: [.regularExpression, .caseInsensitive])
        }
        return s
    }

    /// One wrong, missing, extra or swapped letter in a name of four letters or more. Numbers mean different people: COP 1, COP 2.
    static func isSlip(_ a: String, for b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard a != b, min(x.count, y.count) >= 4, abs(x.count - y.count) <= 1, x.filter(\.isNumber) == y.filter(\.isNumber) else { return false }
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        if x.count == y.count {
            if x[(i + 1)...] == y[(i + 1)...] { return true }
            return i + 1 < x.count && x[i] == y[i + 1] && x[i + 1] == y[i] && x[(i + 2)...] == y[(i + 2)...]
        }
        return x.count > y.count ? x[(i + 1)...] == y[i...] : x[i...] == y[(i + 1)...]
    }

    /// The spelling a rare name was probably meant to have: one that is used at least three times as often.
    private static func usualSpelling(of name: String, in counts: [String: Int]) -> String? {
        guard let uses = counts[name] else { return nil }
        let letters = name.filter(\.isLetter), digits = name.filter(\.isNumber)
        return counts.filter { other, n in
            guard other != name, n >= 3, n >= uses * 3 else { return false }
            // MR ALDER and MR. ALDER, or T.J. and TJ
            if letters.count > 1, letters == other.filter(\.isLetter), digits == other.filter(\.isNumber) { return true }
            return uses == 1 && isSlip(name, for: other)
        }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    // MARK: Checking

    public static func issues(_ elements: [Element], without off: Set<FormatRule> = []) -> [FormatIssue] {
        var out: [FormatIssue] = []
        let texts = elements.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func add(_ rule: FormatRule, _ range: Range<Int>, title: String? = nil, _ fix: [Element]? = nil, _ action: String = "Fix", certain: Bool = true) {
            guard !off.contains(rule) else { return }
            let shown = range.map { texts[$0] }.first { !$0.isEmpty } ?? ""
            out.append(FormatIssue(rule: rule, elements: range, title: title ?? rule.title, excerpt: shown, fix: fix, action: action, isCertain: certain))
        }
        func add(_ rule: FormatRule, _ i: Int, title: String? = nil, _ fix: [Element]? = nil, _ action: String = "Fix", certain: Bool = true) {
            add(rule, i..<(i + 1), title: title, fix, action, certain: certain)
        }

        // Which printed paragraph comes before and after each one, passing over notes and blank lines.
        let printed = elements.indices.filter { elements[$0].kind.isPrinted && !texts[$0].isEmpty }
        var before = [Int?](repeating: nil, count: elements.count), after = before
        var last: Int?
        for i in elements.indices { before[i] = last; if elements[i].kind.isPrinted, !texts[i].isEmpty { last = i } }
        last = nil
        for i in elements.indices.reversed() { after[i] = last; if elements[i].kind.isPrinted, !texts[i].isEmpty { last = i } }
        func kind(_ i: Int?) -> ElementKind? { i.map { elements[$0].kind } }

        var cues: [String: Int] = [:], places: [String: Int] = [:], numbers: [String: Int] = [:]
        for (i, e) in elements.enumerated() where !texts[i].isEmpty {
            if e.kind == .character { cues[SmartType.name(cue(texts[i])), default: 0] += 1 }
            if e.kind == .sceneHeading {
                if let place = SmartType.split(heading(texts[i]))?.place, !place.isEmpty { places[place, default: 0] += 1 }
                if let n = e.sceneNumber { numbers[n, default: 0] += 1 }
            }
        }
        let known = Set(cues.keys)

        // Some scripts leave things out on purpose. Only a break with the script's own habit is worth mentioning.
        func usual(_ n: Int, of total: Int, _ share: Double = 0.8, atLeast least: Int = 3) -> Bool { n >= least && Double(n) >= Double(total) * share }
        let headings = printed.filter { elements[$0].kind == .sceneHeading && texts[$0].uppercased() != "OMITTED" }
        let useIntro = usual(headings.filter { Fountain.isSceneHeading(texts[$0]) }.count, of: headings.count)
        let useTime = usual(headings.filter { SmartType.split(texts[$0])?.time != nil }.count, of: headings.count)
        let useNumbers = usual(headings.filter { elements[$0].sceneNumber != nil }.count, of: headings.count)
        // Loose lines above the first scene are usually an outline.
        let story = elements.firstIndex { $0.kind == .sceneHeading } ?? 0
        let prose = printed.filter { $0 > story && [.action, .dialogue].contains(elements[$0].kind) && isProse(texts[$0]) }
        let useEnds = usual(prose.filter { sentenceEnds.contains(texts[$0].last!) }.count, of: prose.count, 0.9, atLeast: 10)
        let useStarts = usual(prose.filter { !texts[$0].first!.isLowercase }.count, of: prose.count, 0.9, atLeast: 10)

        // Someone who speaks, is interrupted by action, and speaks again.
        var resumed: [Int] = [], speaker: String?
        for i in printed {
            switch elements[i].kind {
            case .character:
                let name = SmartType.name(texts[i])
                if name == speaker, let b = before[i], !elements[b].kind.continuesSpeech { resumed.append(i) }
                speaker = name
            case .sceneHeading, .transition: speaker = nil
            default: break
            }
        }
        func hasContinued(_ i: Int) -> Bool { cue(texts[i]).uppercased().replacingOccurrences(of: "’", with: "'").contains("(CONT'D)") }
        let resumedPlain = usual(resumed.filter(hasContinued).count, of: resumed.count, 0.7) ? Set(resumed.filter { !hasContinued($0) }) : []

        // Where each speaker is first named in the action, up to their first line.
        if !off.contains(.introduction) {
            var spoken: Set<String> = [], firstLine: [(name: String, at: Int)] = []
            for i in printed where elements[i].kind == .character {
                let name = SmartType.name(cue(texts[i]))
                if spoken.insert(name).inserted { firstLine.append((name, i)) }
            }
            var intros: [Int: [(name: String, range: NSRange)]] = [:]
            for (name, at) in firstLine where name.count > 2 && name.contains(where: \.isLetter) {
                // Only as a name: "Nora", not "nora", and not a word like "The Man" that also describes.
                let shown = name.split(separator: " ").map { $0.prefix(1) + $0.dropFirst().lowercased() }.joined(separator: " ")
                let look = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}'’])"#, options: .caseInsensitive)
                for i in printed.prefix(while: { $0 < at }) where i > story && elements[i].kind == .action {
                    let ns = elements[i].text as NSString
                    guard let m = look?.firstMatch(in: ns as String, range: NSRange(location: 0, length: ns.length)) else { continue }
                    if ns.substring(with: m.range) == shown { intros[i, default: []].append((name, m.range)) }
                    break
                }
            }
            for (i, found) in intros.sorted(by: { $0.key < $1.key }) {
                var text = elements[i]
                for f in found.sorted(by: { $0.range.location > $1.range.location }) { text = capitalize(f.range, in: text) }
                let names = found.map(\.name)
                add(.introduction, i, title: names.formatted(.list(type: .and)), [text], "Capitalize", certain: false)
            }
        }

        var speaking = false // whether a cue is open for dialogue to belong to
        for (i, e) in elements.enumerated() {
            let text = texts[i], upper = text.uppercased(), next = after[i], previous = before[i]
            defer {
                if e.kind == .character { speaking = true }
                else if e.kind.isPrinted, !e.kind.continuesSpeech, !text.isEmpty { speaking = false }
            }
            if e.kind == .pageBreak {
                if next == nil || i + 1 < elements.count && elements[i + 1].kind == .pageBreak { add(.pageBreak, i, [], "Remove") }
                continue
            }
            if text.isEmpty {
                if elements.count > 1 { add(.emptyLine, i, [], "Remove") }
                continue
            }
            guard e.kind.isPrinted else { continue }

            let tidy = tidySpaces(e)
            // Spaces at the very end can't be seen and do no harm.
            if tidy.text != replace(e.text, #"[ \t]+$"#, "") { add(.spacing, i, [tidy]) }
            for (open, close) in [("[[", "]]"), ("/*", "*/")] {
                if text.components(separatedBy: open).count != text.components(separatedBy: close).count { add(.openNote, i); break }
            }

            switch e.kind {
            case .action: action(i, e, text, upper, previous, next)
            case .sceneHeading:
                if text != upper { add(.capitals, i, title: "Scene heading not in capitals", [map(e) { $0.uppercased() }]) }
                let fixed = heading(text)
                if fixed != replace(upper, #"\s{2,}"#, " ") { add(.headingPunctuation, i, [with(e, fixed)]) }
                else if upper == "OMITTED" { break }
                else if matches(upper, #"^(INT|EXT|EST)[./]*(EXT|INT)?\.?( *- *.*)?$"#) || SmartType.split(text)?.place.isEmpty == true { add(.headingPlace, i) }
                else if !Fountain.isSceneHeading(text) { if useIntro { add(.headingIntro, i) } }
                else if SmartType.split(text)?.time == nil, useTime { add(.headingTime, i) }

                if let place = SmartType.split(fixed)?.place, let usual = usualSpelling(of: place, in: places), let r = fixed.range(of: place) {
                    add(.placeName, i, title: "Is this \(usual)?", [with(e, fixed.replacingCharacters(in: r, with: usual))], "Use \(usual)", certain: false)
                }
                if kind(next) == .sceneHeading, !elements[(i + 1)..<next!].contains(where: { $0.kind == .synopsis || $0.kind == .note }) { add(.emptyScene, i) }
                if kind(next) == .character { add(.sceneOpening, i) }
                if let n = e.sceneNumber, numbers[n]! > 1 { add(.sceneNumber, i, title: "Scene number \(n) is used \(numbers[n] == 2 ? "twice" : "\(numbers[n]!) times")") }
                else if e.sceneNumber == nil, useNumbers { add(.sceneNumber, i, title: "Scene without a number") }
            case .character:
                let name = SmartType.name(cue(text)), typed = text.prefix { $0 != "(" }
                if !isCapitals(String(typed)) { add(.capitals, i, title: "Character name not in capitals", [with(e, typed.uppercased() + text.dropFirst(typed.count))]) }
                let fixed = cue(text)
                if fixed != text { add(.cuePunctuation, i, [with(e, fixed)]) }
                if !(kind(next)?.continuesSpeech ?? false) { add(.silentCharacter, i) }
                if let usual = usualSpelling(of: name, in: cues), fixed.uppercased().hasPrefix(name) {
                    add(.characterName, i, title: "Is this \(usual)?", [with(e, usual + fixed.dropFirst(name.count))], "Use \(usual)", certain: false)
                }
                if name.count > 37 { add(.longName, i, [Element(.action, runs: e.runs)], "Make Action", certain: false) }
                if e.dual, !(kind(previous)?.continuesSpeech ?? false) {
                    var single = e
                    single.dual = false
                    add(.dualDialogue, i, [single], "Make Single")
                }
                if !e.dual, let previous, elements[previous].kind.continuesSpeech,
                   let earlier = elements[..<previous].lastIndex(where: { $0.kind == .character }), texts[earlier].uppercased() == upper, !elements[earlier].dual {
                    add(.sameSpeaker, i, title: "\(name) speaks twice in a row", [], "Join Speeches", certain: false)
                }
                if resumedPlain.contains(i) { add(.continued, i, [with(e, fixed + " (CONT'D)")], "Add (CONT’D)", certain: false) }
            case .dialogue:
                if Loose.isHeading(text), text.contains(" - ") || matches(text, #"^(INT|EXT)[. ]"#) {
                    add(.headingAsAction, i, [Element(.sceneHeading, heading(text))])
                } else if !speaking {
                    add(.orphanDialogue, i, [Element(.action, runs: e.runs)], "Make Action", certain: false)
                } else if matches(text, #"^\([^()\n]{1,60}\)\s+\S"#), let close = text.firstIndex(of: ")") {
                    var said = e, left = e.text.distance(from: e.text.startIndex, to: e.text.firstIndex(of: ")")!) + 1
                    said.runs = Run.merged(e.runs.map { run in let n = min(left, run.text.count); left -= n; return Run(String(run.text.dropFirst(n)), run.style) })
                    add(.asideInDialogue, i, [Element(.parenthetical, String(text[...close])), tidySpaces(said)])
                }
                sentence(i, e, text, afterCue: kind(previous) == .character)
            case .parenthetical:
                let inside = text.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
                let ext = cue("X (\(inside))")
                if let previous, kind(previous) == .character, previous + 1 == i, ["X (V.O.)", "X (O.S.)", "X (O.C.)"].contains(ext) {
                    add(.extensionAsAside, previous..<(i + 1), [with(elements[previous], cue(texts[previous]) + ext.dropFirst())], "Move Up")
                    break
                }
                var core = replace(inside, #"(?<!\.)\.$"#, "")
                if matches(inside, #"\b\p{Lu}\.$|\b(etc|Mr|Mrs|Dr|vs)\.$"#) { core = inside } // V.O., etc.
                // Brackets of its own in the middle are fine: (to Sam (his son))
                if inside.contains("(") || inside.contains(")") { if !text.hasPrefix("(") || !text.hasSuffix(")") { add(.parentheses, i, [with(e, "(\(inside))")], certain: false) } }
                else if "(\(core))" != text { add(.parentheses, i, [with(e, "(\(core))")]) }
                if !speaking { add(.orphanDialogue, i, title: "Parenthetical with no character above it", [Element(.action, runs: e.runs)], "Make Action", certain: false) }
                else if !(kind(next)?.continuesSpeech ?? false) { add(.trailingAside, i, [Element(.action, tidyAside(core))], "Make Action", certain: false) }
                if text.count > 100 { add(.longAside, i) }
                if let first = core.split(separator: " ").first, SmartType.asides.contains(first.lowercased()) || matches(String(first), #"^\p{Lu}\p{Ll}+(ly|ing)$"#),
                   first.first!.isUppercase, first.dropFirst().allSatisfy(\.isLowercase) {
                    add(.asideStyle, i, [with(e, "(" + core.prefix(1).lowercased() + core.dropFirst() + ")")])
                }
            case .transition:
                if upper == "FADE IN:" || upper == "FADE IN" || upper == "FADE IN." {
                    add(.transitionAtStart, i, [Element(.action, "FADE IN:")], "Move Left")
                    break
                }
                if text != upper { add(.capitals, i, title: "Transition not in capitals", [map(e) { $0.uppercased() }]) }
                if upper.hasSuffix(" TO") || upper.hasSuffix(" TO.") { add(.transitionPunctuation, i, [with(e, replace(text, #"\.$"#, "") + ":")]) }
                else if ["FADE OUT", "FADE OUT:", "FADE TO BLACK", "FADE TO BLACK:", "CUT TO BLACK", "CUT TO BLACK:"].contains(upper) {
                    add(.transitionPunctuation, i, [with(e, replace(text, #":$"#, "") + ".")])
                }
                if let next, kind(next) != .sceneHeading, upper.hasSuffix(" TO:"), !upper.hasPrefix("INTERCUT") { add(.transitionPlace, i) }
            case .shot:
                if text != upper { add(.capitals, i, title: "Shot not in capitals", [map(e) { $0.uppercased() }]) }
            default: break
            }
        }

        func action(_ i: Int, _ e: Element, _ text: String, _ upper: String, _ previous: Int?, _ next: Int?) {
            let better = Loose.tidy([e], known: known)
            if better != [e] {
                // Quotation marks mean it may be action that quotes someone.
                add(better[0].kind == .sceneHeading ? .headingAsAction : .dialogueAsAction, i, better, certain: !matches(text, #":\s+["“]"#))
                return
            }
            if knownTransitions.contains(upper) || knownTransitions.contains(upper + ":") {
                add(.transitionAsAction, i, [Element(.transition, knownTransitions.contains(upper) ? upper : upper + ":")])
                return
            }
            if text == upper, known.contains(SmartType.name(text)), text.count < 38, let next, kind(next) == .dialogue || kind(next) == .parenthetical || kind(next) == .action {
                // Over action it may be a title or a sound, so only dialogue below settles it.
                if kind(next) == .action {
                    add(.characterAsAction, i..<(next + 1), [Element(.character, text)] + elements[(i + 1)..<next].filter { !$0.kind.isPrinted } + [Element(.dialogue, runs: elements[next].runs)],
                        "Make Dialogue", certain: false)
                } else { add(.characterAsAction, i, [Element(.character, text)]) }
                return
            }
            if matches(text, #"^\([^()]{1,60}\)$"#), let previous, let next, kind(previous) == .character || kind(previous) == .dialogue, kind(next) == .dialogue {
                add(.asideAsAction, i, [Element(.parenthetical, runs: e.runs)])
                return
            }
            let units = Array(InlineNotes.strip(e.runs).map(\.text).joined().utf16), lines = Paginator.wrap(units, width: Metrics.of(.action).width).count
            if lines > 6 { add(.longAction, i, title: "\(lines) lines of action in one block") }
            sentence(i, e, text, afterCue: true)
        }

        func sentence(_ i: Int, _ e: Element, _ text: String, afterCue: Bool) {
            guard i > story, isProse(text) else { return }
            if useEnds, !matches(text, #"^[-–—•*]"#), text.last!.isLetter || text.last!.isNumber {
                var ended = tidySpaces(e)
                ended.runs[ended.runs.count - 1].text += "."
                add(.endPunctuation, i, [ended], "Add Period", certain: false)
            }
            if useStarts, afterCue, text.first!.isLowercase, let first = e.runs.first, first.text.first?.isLowercase == true {
                var started = e
                started.runs[0].text = first.text.prefix(1).uppercased() + first.text.dropFirst()
                add(.sentenceStart, i, [started], "Capitalize", certain: false)
            }
        }

        return out.enumerated().sorted { ($0.element.elements.lowerBound, $0.offset) < ($1.element.elements.lowerBound, $1.offset) }.map(\.element)
    }

    private static func isProse(_ text: String) -> Bool { text.split(separator: " ").count > 4 && text != text.uppercased() }

    private static func tidyAside(_ s: String) -> String {
        let s = s.prefix(1).uppercased() + s.dropFirst()
        return s.last.map(sentenceEnds.contains) == true ? s : s + "."
    }

    private static func capitalize(_ range: NSRange, in e: Element) -> Element {
        var new = e, at = 0
        new.runs = e.runs.map { run in
            let ns = run.text as NSString
            let part = NSIntersectionRange(range, NSRange(location: at, length: ns.length)), from = at
            at += ns.length
            guard part.length > 0 else { return run }
            let local = NSRange(location: part.location - from, length: part.length)
            return Run(ns.replacingCharacters(in: local, with: ns.substring(with: local).uppercased()), run.style)
        }
        return new
    }

    // MARK: Fixing

    /// Applies every fix that needs no decision, leaving out the paragraph at `keep`. One fix can reveal another, so it looks again until
    /// nothing is left. Returns where the kept paragraph ends up.
    public static func fixed(_ elements: [Element], keep: Int? = nil, where wanted: (FormatIssue) -> Bool = { _ in true }) -> (elements: [Element], keep: Int?) {
        var list = elements, keep = keep
        for _ in 0..<8 {
            var edge = list.count, changed = false
            for issue in issues(list).reversed() where issue.isCertain && wanted(issue) {
                guard let fix = issue.fix, issue.elements.upperBound <= edge, keep.map(issue.elements.contains) != true else { continue }
                list.replaceSubrange(issue.elements, with: fix)
                if let k = keep, issue.elements.upperBound <= k { keep = k + fix.count - issue.elements.count }
                edge = issue.elements.lowerBound
                changed = true
            }
            if !changed { break }
        }
        return (list, keep)
    }
}
