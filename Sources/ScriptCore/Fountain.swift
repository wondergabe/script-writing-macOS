import Foundation

/// Reads and writes Fountain (https://fountain.io), the plain-text screenplay format.
public enum Fountain {
    // MARK: Line classification

    private static let headingPattern = try! NSRegularExpression(
        pattern: #"^(INT\.?/EXT|EXT\.?/INT|INT|EXT|EST|I\.?/E)[. ]"#, options: .caseInsensitive)

    public static func isSceneHeading(_ text: String) -> Bool {
        headingPattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    static func isUpper(_ s: String) -> Bool {
        s == s.uppercased() && s.rangeOfCharacter(from: .letters) != nil
    }

    static func looksLikeCharacter(_ line: String) -> Bool {
        let name = line.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? line
        return isUpper(name)
    }

    static func looksLikeTransition(_ line: String) -> Bool { isUpper(line) && line.hasSuffix("TO:") }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    // MARK: Parsing

    private static let titleKeys: Set<String> = [
        "title", "credit", "author", "authors", "source", "draft date", "date", "contact",
        "copyright", "notes", "revision", "format", "episode",
    ]

    public static func parse(_ input: String) -> Script {
        var source = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        var lines = source.components(separatedBy: "\n")
        let titlePage = parseTitlePage(&lines)
        return Script(titlePage: titlePage, elements: parseBody(lines))
    }

    /// Parses text with no title page, such as something pasted into a script.
    public static func parseElements(_ input: String) -> [Element] {
        parseBody(input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n"))
    }

    private static func titleField(_ line: String) -> (key: String, value: String)? {
        guard let first = line.first, !first.isWhitespace, let colon = line.firstIndex(of: ":") else { return nil }
        return (trim(String(line[..<colon])), trim(String(line[line.index(after: colon)...])))
    }

    private static func parseTitlePage(_ lines: inout [String]) -> TitlePage {
        // "FADE IN:" also looks like a key, so the first key has to be a known one.
        guard let first = lines.first, let field = titleField(first), titleKeys.contains(field.key.lowercased()) else {
            return TitlePage()
        }
        var fields: [TitlePage.Field] = []
        var i = 0
        while i < lines.count, !trim(lines[i]).isEmpty {
            if let f = titleField(lines[i]) {
                fields.append(.init(f.key, f.value))
            } else if !fields.isEmpty {
                let old = fields[fields.count - 1].value
                fields[fields.count - 1].value = old.isEmpty ? trim(lines[i]) : old + "\n" + trim(lines[i])
            }
            i += 1
        }
        lines.removeFirst(i)
        return TitlePage(fields.map { .init($0.key, plain($0.value)) })
    }

    private static func plain(_ s: String) -> String { parseInline(s).map(\.text).joined() }

    private static func parseBody(_ lines: [String]) -> [Element] {
        var out: [Element] = []
        var i = 0
        var previousBlank = true
        var openAction = false // the last element is an action block this line can extend

        func blank(_ n: Int) -> Bool { n < 0 || n >= lines.count || trim(lines[n]).isEmpty }

        /// Collects text from line `i`, after `open`, up to a line that ends with `close`.
        func enclosed(_ open: String, _ close: String) -> String? {
            let start = trim(lines[i])
            guard start.hasPrefix(open) else { return nil }
            var parts: [String] = []
            for j in i..<lines.count {
                var line = j == i ? String(start.dropFirst(open.count)) : lines[j]
                if let r = line.range(of: close) {
                    guard trim(String(line[r.upperBound...])).isEmpty else { return nil }
                    line = String(line[..<r.lowerBound])
                    parts.append(line)
                    i = j + 1
                    return trimNewlines(parts.map { trim($0).isEmpty ? "" : $0 }.joined(separator: "\n"))
                }
                parts.append(line)
            }
            return nil
        }

        while i < lines.count {
            let raw = lines[i]
            let line = trim(raw)
            if line.isEmpty {
                previousBlank = true
                openAction = false
                i += 1
                continue
            }
            let startsBlock = previousBlank
            previousBlank = false

            if let text = enclosed("/*", "*/") {
                out.append(Element(.omitted, text)); openAction = false; previousBlank = true
                continue
            }
            if let text = enclosed("[[", "]]") {
                out.append(Element(.note, trim(text))); openAction = false; previousBlank = true
                continue
            }

            var single: Element?
            if line.count >= 3, line.allSatisfy({ $0 == "=" }) {
                single = Element(.pageBreak, "")
            } else if line.hasPrefix("=") {
                single = Element(.synopsis, trim(String(line.dropFirst())))
            } else if line.hasPrefix("#") {
                let depth = line.prefix { $0 == "#" }.count
                single = Element(.section, trim(String(line.dropFirst(depth))), depth: depth)
            } else if line.hasPrefix("!!") {
                single = Element(.shot, runs: parseInline(trim(String(line.dropFirst(2)))))
            } else if line.hasPrefix("~") {
                single = Element(.lyrics, runs: parseInline(trim(String(line.dropFirst()))))
            } else if line.hasPrefix(">") {
                let body = trim(String(line.dropFirst()))
                single = body.hasSuffix("<")
                    ? Element(.centered, runs: parseInline(trim(String(body.dropLast()))))
                    : Element(.transition, runs: parseInline(body))
            } else if line.hasPrefix("."), !line.hasPrefix("..") {
                single = heading(trim(String(line.dropFirst())))
            } else if startsBlock, isSceneHeading(line) {
                single = heading(line)
            } else if startsBlock, blank(i + 1), !line.hasPrefix("!"), looksLikeTransition(line) {
                single = Element(.transition, runs: parseInline(line))
            }
            if let single {
                out.append(single)
                openAction = false
                // The next line may start its own block: outlines are often written without blank lines.
                previousBlank = !single.kind.isPrinted
                i += 1
                continue
            }

            let forcedCharacter = line.hasPrefix("@")
            if forcedCharacter || (startsBlock && !line.hasPrefix("!") && looksLikeCharacter(line) && !blank(i + 1)) {
                var cue = forcedCharacter ? trim(String(line.dropFirst())) : line
                let dual = cue.hasSuffix("^")
                if dual { cue = trim(String(cue.dropLast())) }
                out.append(Element(.character, runs: parseInline(cue), dual: dual))
                i += 1
                parseSpeech()
                openAction = false
                previousBlank = true
                continue
            }

            // Action. Leading spaces are kept, as the format asks.
            var text = raw.replacingOccurrences(of: "\t", with: "    ")
            while text.last?.isWhitespace == true { text.removeLast() }
            if line.hasPrefix("!") { text = String(line.dropFirst()) }
            let runs = parseInline(text)
            if openAction {
                out[out.count - 1].runs = Run.merged(out[out.count - 1].runs + [Run("\n")] + runs)
            } else {
                out.append(Element(.action, runs: runs))
                openAction = true
            }
            i += 1
        }

        func parseSpeech() {
            var openDialogue = false
            // A line holding only spaces (two or more) is an intentional blank line within a speech.
            while i < lines.count, !lines[i].isEmpty, !trim(lines[i]).isEmpty || lines[i].count >= 2 {
                let line = trim(lines[i])
                if let text = enclosed("[[", "]]") {
                    out.append(Element(.note, trim(text))); openDialogue = false
                    continue
                }
                if line.hasPrefix("("), line.hasSuffix(")") {
                    out.append(Element(.parenthetical, runs: parseInline(line))); openDialogue = false
                } else if line.hasPrefix("~") {
                    out.append(Element(.lyrics, runs: parseInline(trim(String(line.dropFirst()))))); openDialogue = false
                } else if openDialogue {
                    out[out.count - 1].runs = Run.merged(out[out.count - 1].runs + [Run("\n")] + parseInline(line))
                } else {
                    out.append(Element(.dialogue, runs: parseInline(line))); openDialogue = true
                }
                i += 1
            }
        }
        return out
    }

    private static func trimNewlines(_ s: String) -> String { s.trimmingCharacters(in: .newlines) }

    private static func heading(_ line: String) -> Element {
        if line.hasSuffix("#"), let open = line.dropLast().lastIndex(of: "#") {
            let number = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
            if !number.isEmpty, !number.contains(" ") {
                return Element(.sceneHeading, runs: parseInline(trim(String(line[..<open]))), sceneNumber: number)
            }
        }
        return Element(.sceneHeading, runs: parseInline(line))
    }

    // MARK: Emphasis

    private static let escapable: Set<Character> = ["*", "_", "\\", "!"]

    public static func parseInline(_ text: String) -> [Run] {
        guard text.contains(where: { $0 == "*" || $0 == "_" || $0 == "\\" }) else { return Run.merged([Run(text)]) }
        var out: [Run] = []
        for (n, line) in text.components(separatedBy: "\n").enumerated() {
            if n > 0 { out.append(Run("\n")) }
            out += parseEmphasis(Array(line), [])
        }
        return Run.merged(out)
    }

    private static func parseEmphasis(_ c: [Character], _ style: TextStyle) -> [Run] {
        var out: [Run] = []
        var i = 0
        func runLength(_ at: Int) -> Int {
            var n = at
            while n < c.count, c[n] == c[at] { n += 1 }
            return n - at
        }
        func closer(_ mark: Character, _ size: Int, from start: Int) -> Int? {
            guard start < c.count, !c[start].isWhitespace else { return nil }
            var j = start
            while j < c.count {
                if c[j] == "\\", j + 1 < c.count, escapable.contains(c[j + 1]) { j += 2; continue }
                guard c[j] == mark else { j += 1; continue }
                let n = runLength(j)
                if j > start, !c[j - 1].isWhitespace {
                    if n == size { return j }
                    if mark == "*", n == 3, size < 3 { return j + 3 - size }
                }
                j += n
            }
            return nil
        }
        scan: while i < c.count {
            if c[i] == "\\", i + 1 < c.count, escapable.contains(c[i + 1]) {
                out.append(Run(String(c[i + 1]), style))
                i += 2
                continue
            }
            if c[i] == "*" || c[i] == "_" {
                let length = runLength(i)
                let sizes = c[i] == "_" ? [1] : Array((1...3).reversed().drop { $0 > length })
                for size in sizes {
                    if let end = closer(c[i], size, from: i + size) {
                        let added: TextStyle = c[i] == "_" ? .underline
                            : size == 3 ? [.bold, .italic] : size == 2 ? .bold : .italic
                        out += parseEmphasis(Array(c[(i + size)..<end]), style.union(added))
                        i = end + size
                        continue scan
                    }
                }
                out.append(Run(String(c[i..<(i + length)]), style))
                i += length
                continue
            }
            out.append(Run(String(c[i]), style))
            i += 1
        }
        return out
    }

    private static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "*" || $0 == "_" || $0 == "\\" }) else { return s }
        let c = Array(s)
        var out = ""
        for (i, ch) in c.enumerated() {
            if ch == "*" || ch == "_" {
                out += "\\"
            } else if ch == "\\", i + 1 == c.count || escapable.contains(c[i + 1]) {
                out += "\\"
            }
            out.append(ch)
        }
        return out
    }

    /// Markers have to touch the words they style, so spaces at a style's edges lose it.
    static func normalized(_ runs: [Run]) -> [Run] {
        var pieces: [(text: String, style: TextStyle, space: Bool)] = []
        for run in Run.merged(runs) {
            for ch in run.text {
                let space = ch.isWhitespace
                if let last = pieces.last, last.style == run.style, last.space == space {
                    pieces[pieces.count - 1].text.append(ch)
                } else {
                    pieces.append((String(ch), run.style, space))
                }
            }
        }
        for i in pieces.indices where pieces[i].space {
            let before = pieces[..<i].last { !$0.space }?.style ?? []
            let after = pieces[(i + 1)...].first { !$0.space }?.style ?? []
            pieces[i].style = before.intersection(after)
        }
        return Run.merged(pieces.map { Run($0.text, $0.style) })
    }

    /// One line's worth of runs as Fountain text.
    public static func writeInline(_ runs: [Run]) -> String {
        let runs = normalized(runs)
        guard runs.contains(where: { !$0.style.isEmpty }) else { return escape(runs.map(\.text).joined()) }
        var out = ""
        var open: [TextStyle] = []
        func mark(_ s: TextStyle) -> String { s == .bold ? "**" : s == .italic ? "*" : "_" }
        for (i, run) in runs.enumerated() {
            while !open.isEmpty, !open.allSatisfy({ run.style.contains($0) }) { out += mark(open.removeLast()) }
            let missing = [TextStyle.underline, .bold, .italic].filter { run.style.contains($0) && !open.contains($0) }
            func reach(_ s: TextStyle) -> Int { runs[i...].prefix { $0.style.contains(s) }.count }
            for s in missing.enumerated().sorted(by: { (reach($0.element), -$0.offset) > (reach($1.element), -$1.offset) }) {
                out += mark(s.element)
                open.append(s.element)
            }
            out += escape(run.text)
        }
        while let s = open.popLast() { out += mark(s) }
        // Some mixes, such as bold directly against italic, have no Fountain spelling. Keep the words.
        return parseInline(out) == runs ? out : escape(runs.map(\.text).joined())
    }

    private static func splitLines(_ runs: [Run]) -> [[Run]] {
        var out: [[Run]] = [[]]
        for run in runs {
            for (n, part) in run.text.components(separatedBy: "\n").enumerated() {
                if n > 0 { out.append([]) }
                if !part.isEmpty { out[out.count - 1].append(Run(part, run.style)) }
            }
        }
        return out
    }

    // MARK: Writing

    public static func write(_ script: Script) -> String {
        var blocks: [String] = []
        if !script.titlePage.isEmpty {
            blocks.append(script.titlePage.fields.filter { !$0.value.isEmpty }.map { field in
                let lines = field.value.components(separatedBy: "\n").filter { !trim($0).isEmpty }.map(escape)
                return lines.count == 1 ? "\(field.key): \(lines[0])"
                    : "\(field.key):\n" + lines.map { "    " + $0 }.joined(separator: "\n")
            }.joined(separator: "\n"))
        }
        blocks += writeBlocks(script.elements)
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }

    public static func write(elements: [Element]) -> String { writeBlocks(elements).joined(separator: "\n\n") }

    private static func writeBlocks(_ all: [Element]) -> [String] {
        let elements = all.filter { $0.kind == .pageBreak || !trim($0.text.replacingOccurrences(of: "\n", with: "")).isEmpty }
        var blocks: [String] = []
        var inSpeech = false
        for (i, e) in elements.enumerated() {
            let next = i + 1 < elements.count ? elements[i + 1] : nil
            let lines = splitLines(e.runs).map(writeInline)
            let flat = lines.map(trim).filter { !$0.isEmpty }.joined(separator: " ")
            let plainFlat = trim(e.text.replacingOccurrences(of: "\n", with: " "))

            if inSpeech {
                var body: String?
                switch e.kind {
                case .dialogue: body = lines.map { trim($0).isEmpty ? "  " : $0 }.joined(separator: "\n")
                case .parenthetical: body = parenthesized(flat)
                case .lyrics: body = lines.map { "~" + $0 }.joined(separator: "\n")
                case .note where next?.kind.continuesSpeech == true: body = noteText(e)
                default: break
                }
                if let body {
                    blocks[blocks.count - 1] += "\n" + body
                    continue
                }
                inSpeech = false
            }

            switch e.kind {
            case .sceneHeading:
                let natural = isSceneHeading(plainFlat) && isSceneHeading(flat)
                blocks.append((natural ? "" : ".") + flat + (e.sceneNumber.map { " #\($0)#" } ?? ""))
            case .action, .dialogue:
                // Fountain has no blank lines inside an action paragraph, so they start a new one.
                for chunk in lines.split(whereSeparator: { trim($0).isEmpty }) {
                    blocks.append(chunk.map(forceAction).joined(separator: "\n"))
                }
            case .parenthetical:
                blocks.append(forceAction(parenthesized(flat)))
            case .character:
                let speaks = next?.kind.continuesSpeech == true
                    || (next?.kind == .note && elements.dropFirst(i + 2).first?.kind.continuesSpeech == true)
                let natural = speaks && looksLikeCharacter(flat) && forceAction(flat) == "!" + flat && !isSceneHeading(flat)
                blocks.append((natural ? "" : "@") + flat + (e.dual ? " ^" : ""))
                inSpeech = true
            case .transition: blocks.append(looksLikeTransition(flat) && !isSceneHeading(flat) ? flat : "> " + flat)
            case .shot: blocks.append("!!" + flat)
            case .centered: blocks.append("> \(flat) <")
            case .lyrics: blocks.append(lines.map { "~" + $0 }.joined(separator: "\n"))
            case .section: blocks.append(String(repeating: "#", count: max(1, e.depth)) + " " + plainFlat)
            case .synopsis: blocks.append("= " + plainFlat)
            case .note: blocks.append(noteText(e))
            case .omitted: blocks.append("/*\n\(e.text)\n*/")
            case .pageBreak:
                blocks.append("===")
                if !plainFlat.isEmpty { blocks.append(forceAction(flat)) }
            }
        }
        return blocks
    }

    private static func noteText(_ e: Element) -> String {
        "[[" + e.text.components(separatedBy: "\n").map { trim($0).isEmpty ? "  " : $0 }.joined(separator: "\n") + "]]"
    }

    private static func parenthesized(_ s: String) -> String {
        s.hasPrefix("(") && s.hasSuffix(")") ? s : "(" + s + ")"
    }

    /// Adds "!" to a line of action that would otherwise be read as something else.
    private static func forceAction(_ line: String) -> String {
        let t = trim(line)
        if t.hasPrefix("!") { return "\\" + t }
        let special = ["#", "=", ">", "~", "@", "[[", "/*"].contains { t.hasPrefix($0) } || (t.hasPrefix(".") && !t.hasPrefix(".."))
        return special || isSceneHeading(t) || looksLikeCharacter(t) ? "!" + line : line
    }
}
