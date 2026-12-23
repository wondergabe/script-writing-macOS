import Foundation

public enum Paper: String, CaseIterable, Sendable {
    case letter, a4
    public var width: Double { self == .letter ? 612 : 595 }
    public var height: Double { self == .letter ? 792 : 842 }
    public var title: String { self == .letter ? "US Letter" : "A4" }
    /// Twelve-point lines between one-inch margins.
    public var lines: Int { Int((height - 2 * Metrics.margin) / Metrics.lineHeight) }
}

public struct Metrics: Sendable {
    public enum Align: Sendable { case left, right, center }

    public static let margin = 72.0
    public static let lineHeight = 12.0
    public static let charWidth = 7.2
    public static let bodyLeft = 108.0

    /// Distance from the paper's left edge, in points.
    public var left: Double
    /// Characters per line.
    public var width: Int
    public var align: Align = .left
    /// Blank lines above.
    public var before: Int

    public static func of(_ kind: ElementKind) -> Metrics {
        switch kind {
        case .sceneHeading: return Metrics(left: 108, width: 60, before: 2)
        case .character: return Metrics(left: 252, width: 37, before: 1)
        case .parenthetical: return Metrics(left: 216, width: 25, before: 0)
        case .dialogue, .lyrics: return Metrics(left: 180, width: 35, before: 0)
        case .transition: return Metrics(left: 108, width: 60, align: .right, before: 1)
        case .centered: return Metrics(left: 108, width: 60, align: .center, before: 1)
        default: return Metrics(left: 108, width: 60, before: 1)
        }
    }

    /// Columns for two speeches printed side by side.
    static func dual(_ kind: ElementKind, second: Bool) -> Metrics {
        var m = of(kind)
        let origin = second ? 331.2 : 108.0
        switch kind {
        case .character: m.left = origin + 7 * charWidth; m.width = 21
        case .parenthetical: m.left = origin + 3 * charWidth; m.width = 22
        default: m.left = origin; m.width = 29
        }
        return m
    }
}

public struct PageLine: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public var x: Double
        public var width: Int
        public var align: Metrics.Align
        public var runs: [Run]
        public var text: String { runs.map(\.text).joined() }
    }

    public var segments: [Segment] = []
    /// Index of the element this line belongs to, and where the line starts in it (UTF-16).
    public var element: Int
    public var offset: Int
    public var sceneNumber: String?
    /// "(MORE)" and repeated "(CONT'D)" cues, which exist only on the page.
    public var isGenerated = false
    public var text: String { segments.map(\.text).joined(separator: "  ") }
}

public struct Page: Sendable {
    /// nil is a blank line.
    public var lines: [PageLine?] = []
    public init(lines: [PageLine?] = []) { self.lines = lines }
    public var isEmpty: Bool { lines.allSatisfy { $0 == nil } }
}

public struct Pagination: Sendable {
    public var pages: [Page]
    /// Page index on which each element starts.
    public var pageOfElement: [Int]
    /// Printed lines each element takes, counting the blank lines above it.
    public var linesOfElement: [Int]

    public init(pages: [Page], pageOfElement: [Int], linesOfElement: [Int]) {
        self.pages = pages
        self.pageOfElement = pageOfElement
        self.linesOfElement = linesOfElement
    }

    /// Length in eighths of a page, the way productions count scenes.
    public func eighths(_ elements: Range<Int>, paper: Paper) -> Int {
        let lines = elements.reduce(0) { $0 + linesOfElement[$1] }
        return lines == 0 ? 0 : max(1, Int((Double(lines) / Double(paper.lines) * 8).rounded()))
    }

    public static func formatEighths(_ n: Int) -> String {
        let whole = n / 8, rest = n % 8
        if rest == 0 { return "\(whole)" }
        return whole == 0 ? "\(rest)/8" : "\(whole) \(rest)/8"
    }
}

public struct Paginator {
    public enum Mode: Sendable {
        /// The finished page: outline and notes left out, dual dialogue side by side.
        case print
        /// What the editor shows: every paragraph, in order, in a single column.
        case editor
    }

    public var paper: Paper
    public var mode: Mode

    public init(paper: Paper = .letter, mode: Mode = .print) {
        self.paper = paper
        self.mode = mode
    }

    // MARK: Wrapping

    /// Breaks text into lines of at most `width` characters. Ranges are UTF-16 and cover all of the text.
    public static func wrap(_ s: [UInt16], width: Int) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        while start < s.count {
            var i = start, breakAt = -1, column = 0
            var end = s.count
            while i < s.count {
                let c = s[i]
                if c == 10 || c == 0x2028 { end = i + 1; break }
                if c == 32 {
                    // Spaces hang past the margin rather than starting a line.
                    column += 1; i += 1; breakAt = i
                    continue
                }
                if column >= width {
                    end = breakAt > start ? breakAt : i
                    if breakAt <= start, (0xDC00...0xDFFF).contains(c), i - 1 > start { end = i - 1 }
                    break
                }
                column += 1; i += 1
                if (c == 45 || c == 0x2014 || c == 0x2013), i < s.count, s[i] != 32 { breakAt = i }
            }
            lines.append(start..<end)
            start = end
        }
        if s.isEmpty || s.last == 10 || s.last == 0x2028 { lines.append(s.count..<s.count) }
        return lines
    }

    private static func slice(_ runs: [Run], _ units: [UInt16], _ range: Range<Int>) -> [Run] {
        var end = range.upperBound
        while end > range.lowerBound, [32, 10, 0x2028].contains(units[end - 1]) { end -= 1 }
        var out: [Run] = [], position = 0
        for run in runs {
            let length = run.text.utf16.count
            let from = max(range.lowerBound, position), to = min(end, position + length)
            if from < to { out.append(Run(String(decoding: units[from..<to], as: UTF16.self), run.style)) }
            position += length
            if position >= end { break }
        }
        return Run.merged(out)
    }

    private func lines(_ e: Element, _ index: Int, _ m: Metrics) -> [PageLine] {
        let runs = mode == .print ? InlineNotes.strip(e.runs) : e.runs
        let units = Array(runs.map(\.text).joined().utf16)
        return Self.wrap(units, width: m.width).enumerated().map { n, range in
            PageLine(segments: [.init(x: m.left, width: m.width, align: m.align, runs: Self.slice(runs, units, range))],
                     element: index, offset: range.lowerBound, sceneNumber: n == 0 ? e.sceneNumber : nil)
        }
    }

    // MARK: Pages

    private struct Item {
        var index: Int
        var kind: ElementKind
        var before: Int
        var lines: [PageLine]
    }

    public func paginate(_ elements: [Element]) -> Pagination {
        let capacity = paper.lines
        var pages = [Page()]
        var pageOf = [Int](repeating: 0, count: elements.count)
        var lineCount = [Int](repeating: 0, count: elements.count)

        // Lay every paragraph out first; page breaks then only need to count lines.
        var items: [Item] = []
        var i = 0
        while i < elements.count {
            let e = elements[i]
            if mode == .print, let end = dualEnd(elements, i) {
                items.append(dualItem(elements, i, end))
                i = end
                continue
            }
            if mode == .editor || e.kind == .pageBreak || (e.kind.isPrinted && !e.text.isEmpty) {
                var before = Metrics.of(e.kind).before
                // Song lyrics outside a speech need air above them.
                if e.kind == .lyrics, let last = items.last?.kind, !last.continuesSpeech, last != .character { before = 1 }
                items.append(Item(index: i, kind: e.kind, before: before,
                                  lines: e.kind == .pageBreak && mode == .print ? [] : lines(e, i, .of(e.kind))))
            }
            i += 1
        }

        func used() -> Int { pages[pages.count - 1].lines.count }
        func newPage() { pages.append(Page()) }
        func put(_ before: Int, _ lines: some Sequence<PageLine>, countFor index: Int) {
            let p = pages.count - 1
            let gap = pages[p].lines.isEmpty ? 0 : before
            pages[p].lines += [PageLine?](repeating: nil, count: gap)
            var n = gap
            for line in lines { pages[p].lines.append(line); n += 1 }
            lineCount[index] += n
        }

        /// Lines that have to stay together at the start of an item.
        func lead(_ k: Int) -> Int {
            guard k < items.count else { return 0 }
            let it = items[k]
            switch it.kind {
            case .pageBreak: return 0
            case .sceneHeading, .shot, .section, .synopsis: return it.before + it.lines.count + min(8, lead(k + 1))
            case .character:
                var n = it.before + it.lines.count
                var j = k + 1
                while j < items.count, items[j].kind == .parenthetical { n += items[j].lines.count; j += 1 }
                if j < items.count, items[j].kind.continuesSpeech { n += min(2, items[j].lines.count) }
                return n
            default: return it.before + (it.lines.count <= 3 ? it.lines.count : 2)
            }
        }

        var k = 0
        while k < items.count {
            let it = items[k]

            if it.kind == .pageBreak {
                pageOf[it.index] = pages.count - 1
                if !it.lines.isEmpty {
                    if used() + it.before + 1 > capacity { newPage(); pageOf[it.index] = pages.count - 1 }
                    put(it.before, it.lines, countFor: it.index)
                }
                if used() > 0, k + 1 < items.count { newPage() }
                k += 1
                continue
            }

            if it.kind == .character {
                var end = k + 1
                while end < items.count, items[end].kind.continuesSpeech { end += 1 }
                placeSpeech(k..<end)
                k = end
                continue
            }

            let gap = used() == 0 ? 0 : it.before
            let keep = [.sceneHeading, .shot, .section, .synopsis].contains(it.kind)
            let need = keep ? lead(k) - it.before : it.lines.count
            if used() + gap + need <= capacity {
                pageOf[it.index] = pages.count - 1
                put(it.before, it.lines, countFor: it.index)
            } else {
                var rest = it.lines[...]
                // Split long paragraphs, leaving at least two lines on each side.
                let room = capacity - used() - gap
                if !keep, it.lines.count >= 4, room >= 2 {
                    let take = min(room, rest.count - 2)
                    pageOf[it.index] = pages.count - 1
                    put(it.before, rest.prefix(take), countFor: it.index)
                    rest = rest.dropFirst(take)
                } else if used() > 0 {
                    newPage()
                    pageOf[it.index] = pages.count - 1
                    let take = min(capacity, rest.count)
                    put(0, rest.prefix(take), countFor: it.index)
                    rest = rest.dropFirst(take)
                }
                while !rest.isEmpty {
                    if used() > 0 { newPage() }
                    let take = min(capacity, rest.count)
                    put(0, rest.prefix(take), countFor: it.index)
                    rest = rest.dropFirst(take)
                }
            }
            k += 1
        }

        func placeSpeech(_ range: Range<Int>) {
            let cue = items[range.lowerBound]
            var flat: [(line: PageLine, kind: ElementKind)] = []
            for n in range { flat += items[n].lines.map { ($0, items[n].kind) } }

            func emit(_ part: ArraySlice<(line: PageLine, kind: ElementKind)>) {
                for (line, _) in part {
                    if line.offset == 0 { pageOf[line.element] = pages.count - 1 }
                    let first = line.element == cue.index && line.offset == 0
                    put(first ? cue.before : 0, [line], countFor: line.element)
                }
            }
            /// A break may follow dialogue once two spoken lines are down, if two more lines remain.
            func canBreak(after n: Int, from start: Int) -> Bool {
                guard flat[n - 1].kind == .dialogue || flat[n - 1].kind == .lyrics, flat.count - n >= 2 else { return false }
                return flat[start..<n].filter { $0.kind == .dialogue || $0.kind == .lyrics }.count >= 2
            }

            var start = 0
            while start < flat.count {
                let gap = used() == 0 || start > 0 ? 0 : cue.before
                let room = capacity - used() - gap
                if flat.count - start <= room { emit(flat[start...]); return }
                var cut = min(flat.count, start + room - 1) // one line for (MORE)
                while cut > start, !canBreak(after: cut, from: start) { cut -= 1 }
                if cut <= start {
                    if used() > (start > 0 ? 1 : 0) { newPage(); if start > 0 { contd() }; continue }
                    cut = min(flat.count, start + max(1, room - 1)) // a single speech longer than a page
                }
                emit(flat[start..<cut])
                generated("(MORE)", Metrics.of(.parenthetical).left, after: flat[cut - 1].line)
                newPage()
                start = cut
                contd()
            }

            func contd() {
                var name = cue.lines.first?.text ?? ""
                if !name.uppercased().contains("CONT'D"), !name.uppercased().contains("CONT’D") { name += " (CONT'D)" }
                generated(name, Metrics.of(.character).left, after: flat[start].line)
            }
            func generated(_ text: String, _ x: Double, after line: PageLine) {
                pages[pages.count - 1].lines.append(PageLine(
                    segments: [.init(x: x, width: 45, align: .left, runs: [Run(text)])],
                    element: line.element, offset: line.offset, isGenerated: true))
            }
        }

        if pages.count > 1, pages.last!.isEmpty { pages.removeLast() }
        return Pagination(pages: pages, pageOfElement: pageOf, linesOfElement: lineCount)
    }

    // MARK: Dual dialogue

    private func speechEnd(_ e: [Element], _ start: Int) -> Int {
        var j = start + 1
        while j < e.count, e[j].kind.continuesSpeech || e[j].kind == .note { j += 1 }
        return j
    }

    private func dualEnd(_ e: [Element], _ i: Int) -> Int? {
        guard e[i].kind == .character, !e[i].dual else { return nil }
        let second = speechEnd(e, i)
        guard second < e.count, e[second].kind == .character, e[second].dual else { return nil }
        return speechEnd(e, second)
    }

    private func dualItem(_ e: [Element], _ start: Int, _ end: Int) -> Item {
        let middle = speechEnd(e, start)
        func column(_ range: Range<Int>, _ second: Bool) -> [PageLine] {
            range.filter { e[$0].kind.isPrinted && !e[$0].text.isEmpty }
                .flatMap { lines(e[$0], $0, .dual(e[$0].kind, second: second)) }
        }
        let left = column(start..<middle, false), right = column(middle..<end, true)
        let rows = (0..<max(left.count, right.count)).map { n -> PageLine in
            var row = n < left.count ? left[n] : PageLine(element: start, offset: 0)
            if n < right.count { row.segments += right[n].segments }
            return row
        }
        // Treated as one block so that both speakers stay on the same page.
        return Item(index: start, kind: .action, before: 1, lines: rows)
    }
}
