import Foundation

/// Reads quick, unformatted writing, like "sam (quietly): hey", and turns it into script paragraphs.
public enum Loose {
    /// Words before a colon that are labels, not people.
    private static let labels: Set<String> = [
        "NOTE", "NOTES", "TODO", "IDEA", "TITLE", "SUPER", "CAPTION", "SUBTITLE", "CHYRON", "CARD", "TEXT", "SIGN", "SCREEN", "INSERT", "MONTAGE",
        "SERIES", "FLASHBACK", "INTERCUT", "ACT", "SCENE", "CHAPTER", "PART", "EPISODE", "TIME", "DAY", "NIGHT", "MORNING", "LATER", "THEN", "NOW",
        "MEANWHILE", "SUDDENLY", "FINALLY", "BEAT", "PAUSE", "CUT", "FADE", "DISSOLVE", "TO", "IN", "OUT", "ON", "AT", "INSIDE", "OUTSIDE", "ANGLE", "CLOSE",
        "SHOT", "POV", "WARNING", "REMEMBER", "QUESTION", "ANSWER", "ALSO", "AND", "BUT", "OR", "SO", "HE", "SHE", "THEY", "IT", "WE", "I", "YOU", "THIS",
        "THAT", "THESE", "HIS", "HER", "THEIR", "EXAMPLE", "TODAY", "TOMORROW", "SILENCE", "SOUND", "MUSIC", "SFX", "VFX", "READS", "SAYS", "SETTING",
        "CHARACTERS", "CAST", "LOGLINE", "THEME", "SUMMARY", "SYNOPSIS", "INT", "EXT", "RESULT", "ONE", "TWO", "THREE", "FIRST", "SECOND", "NEXT", "LAST",
    ]

    private static let speechPattern = try! NSRegularExpression(
        pattern: #"^\s*(\p{L}[\p{L}\p{N}.'’#-]*(?: [\p{L}\p{N}.'’#-]+){0,2})\s*(\([^()]{1,40}\))?\s*:\s+(.*)$"#, options: .dotMatchesLineSeparators)

    private static let extensions = ["VO": "V.O.", "OS": "O.S.", "OC": "O.C.", "CONTD": "CONT'D"]

    /// A line such as "Sam: hey" as a cue and a speech, or nil when it isn't one. A name nobody has used yet needs a capital.
    /// The speech comes last, and is empty when only "Sam: " has been typed.
    public static func speech(_ runs: [Run], known: Set<String>) -> [Element]? {
        let text = runs.map(\.text).joined(), ns = text as NSString
        guard text.contains(":"), let m = speechPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let typed = ns.substring(with: m.range(at: 1)), name = typed.uppercased()
        if !known.contains(name) {
            let words = typed.split(separator: " ")
            guard words.allSatisfy({ $0.first!.isUppercase || $0.first!.isNumber || $0.first == "#" }),
                  !words.contains(where: { labels.contains($0.uppercased().trimmingCharacters(in: .punctuationCharacters)) }) else { return nil }
        }
        var out = [Element(.character, name)]
        if m.range(at: 2).location != NSNotFound {
            let aside = ns.substring(with: m.range(at: 2)).dropFirst().dropLast()
            if let ext = extensions[aside.uppercased().filter(\.isLetter)] { out[0] = Element(.character, "\(name) (\(ext))") }
            else { out.append(Element(.parenthetical, "(\(aside))")) }
        }
        out.append(Element(.dialogue, runs: drop(m.range(at: 3).location, from: runs)))
        return out
    }

    private static func drop(_ count: Int, from runs: [Run]) -> [Run] {
        var left = count
        return runs.compactMap { run in
            let ns = run.text as NSString, n = min(left, ns.length)
            left -= n
            return n == ns.length ? nil : Run(ns.substring(from: n), run.style)
        }
    }

    private static func lines(_ runs: [Run]) -> [[Run]] {
        var out: [[Run]] = [[]]
        for run in runs {
            for (n, part) in run.text.components(separatedBy: "\n").enumerated() {
                if n > 0 { out.append([]) }
                if !part.isEmpty { out[out.count - 1].append(Run(part, run.style)) }
            }
        }
        return out.filter { !$0.map(\.text).joined().trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// In rough notes, a short line in capitals above ordinary writing is someone about to speak.
    private static func isCue(_ text: String, before next: String) -> Bool {
        let words = SmartType.name(text).split(separator: " ")
        return (1...3).contains(words.count) && text.last.map { $0.isLetter || $0.isNumber || $0 == ")" } == true && Fountain.looksLikeCharacter(text)
            && !words.contains { labels.contains(String($0)) } && !Fountain.isUpper(next) && !isHeading(next) && speech([Run(next)], known: []) == nil
    }

    /// Whether an action paragraph was plainly meant as a scene heading.
    static func isHeading(_ text: String) -> Bool { text.count < 80 && !text.contains("\n") && Fountain.isSceneHeading(text) }

    /// "INT KITCHEN" with the period it should have.
    static func heading(_ text: String) -> String {
        let s = text.trimmingCharacters(in: .whitespaces).uppercased()
        for intro in ["INT ", "EXT ", "EST "] where s.hasPrefix(intro) { return intro.dropLast() + ". " + s.dropFirst(4).trimmingCharacters(in: .whitespaces) }
        return s
    }

    /// Finds the headings and speeches inside plain action. Paragraphs that are already something else are left alone.
    public static func tidy(_ elements: [Element], known: Set<String> = []) -> [Element] {
        var known = known
        for e in elements where e.kind == .character && !e.text.contains(":") { known.insert(SmartType.name(e.text)) }

        // "SAM: HEY" in capitals reads as a cue at first, with the lines below it as what is said.
        var source: [Element] = [], misread = false
        for e in elements {
            if e.kind == .character { misread = speech(e.runs, known: known) != nil }
            else if !e.kind.continuesSpeech { misread = false }
            source.append(misread ? Element(.action, runs: e.runs) : e)
        }
        // Someone named once with a capital is known in the lines around it too.
        for e in source where e.kind == .action {
            for line in lines(e.runs) { if let cue = speech(line, known: known)?.first { known.insert(SmartType.name(cue.text)) } }
        }

        return source.flatMap { e -> [Element] in
            if e.kind == .sceneHeading, e.runs.count == 1, Fountain.isSceneHeading(e.text) {
                return [Element(.sceneHeading, runs: [Run(heading(e.text), e.runs[0].style)], sceneNumber: e.sceneNumber)]
            }
            guard e.kind == .action else { return [e] }
            let all = lines(e.runs)
            let isRough = all.contains { isHeading($0.map(\.text).joined()) || speech($0, known: known) != nil }
            var out: [Element] = [], found = false, i = 0
            while i < all.count {
                let text = all[i].map(\.text).joined().trimmingCharacters(in: .whitespaces)
                if isHeading(text) {
                    out.append(Element(.sceneHeading, heading(text))); found = true
                } else if let said = speech(all[i], known: known) {
                    out += said; found = true
                } else if all.count > 1, Fountain.looksLikeTransition(text) {
                    out.append(Element(.transition, text)); found = true
                } else if i + 1 < all.count, text == text.uppercased(), known.contains(SmartType.name(text)) || (isRough && isCue(text, before: all[i + 1].map(\.text).joined())) {
                    out += [Element(.character, text), Element(.dialogue, runs: all[i + 1])]
                    found = true
                    i += 1
                } else {
                    out.append(Element(.action, runs: all[i]))
                }
                i += 1
            }
            return found ? out : [e]
        }
    }
}
