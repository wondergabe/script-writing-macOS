import Foundation

/// The parts of an element that belong to the whole paragraph.
public struct LineMeta: Codable, Hashable, Sendable {
    public var kind: ElementKind
    public var dual = false
    public var number: String?
    public var depth = 1
    public init(_ e: Element) { kind = e.kind; dual = e.dual; number = e.sceneNumber; depth = e.depth }
    public init(_ kind: ElementKind) { self.kind = kind }
}

/// A script as one flat run of characters, which is the form simultaneous edits are merged in.
/// Every paragraph ends with "\n", and that character carries the paragraph's type.
public struct LinearDoc: Codable, Hashable, Sendable {
    public internal(set) var units: [UInt16] = [10]
    public internal(set) var styles: [UInt8] = [0]
    public internal(set) var lines: [LineMeta] = [LineMeta(.sceneHeading)]

    public init(_ elements: [Element]) {
        guard !elements.isEmpty else { return }
        units = []; styles = []; lines = []
        for e in elements {
            for run in e.runs {
                let u = run.text.utf16.map { $0 == 10 ? 0x2028 : $0 }
                units += u
                styles += [UInt8](repeating: UInt8(run.style.rawValue), count: u.count)
            }
            units.append(10); styles.append(0)
            lines.append(LineMeta(e))
        }
    }

    public var count: Int { units.count }

    /// Whether every part agrees, which is checked on anything that arrives from another computer.
    public var isSound: Bool {
        units.last == 10 && units.count == styles.count && lines.count == units.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
    }

    public var elements: [Element] {
        var out: [Element] = [], start = 0, line = 0
        for i in units.indices where units[i] == 10 {
            var runs: [Run] = [], from = start
            while from < i {
                var to = from
                while to < i, styles[to] == styles[from] { to += 1 }
                let text = String(decoding: units[from..<to], as: UTF16.self).replacingOccurrences(of: "\u{2028}", with: "\n")
                runs.append(Run(text, TextStyle(rawValue: Int(styles[from]))))
                from = to
            }
            let m = lines[line]
            out.append(Element(m.kind, runs: runs, dual: m.dual, sceneNumber: m.number, depth: m.depth))
            start = i + 1
            line += 1
        }
        return out
    }
}

/// An edit, written as steps that walk through the script from its start.
///
/// Two edits made at the same moment can be rewritten to follow one another (`transformed`), so that
/// everyone ends with the same script whichever order the edits reach them in.
public struct Delta: Codable, Hashable, Sendable {
    public enum Step: Codable, Hashable, Sendable {
        /// Moves past characters, optionally restyling them. `line` is only used on a single "\n".
        case keep(Int, style: UInt8?, line: LineMeta?)
        case text(String, style: UInt8)
        case line(LineMeta)
        case drop(Int)

        public var length: Int {
            switch self {
            case .keep(let n, _, _), .drop(let n): return n
            case .text(let s, _): return s.utf16.count
            case .line: return 1
            }
        }

        var isInsert: Bool {
            switch self {
            case .text, .line: return true
            default: return false
            }
        }

        /// The part of a step from `offset`, `n` characters long.
        func slice(_ offset: Int, _ n: Int) -> Step {
            switch self {
            case .keep(_, let s, let l): return .keep(n, style: s, line: l)
            case .drop: return .drop(n)
            case .line: return self
            case .text(let s, let style):
                if offset == 0, n == s.utf16.count { return self }
                return .text(String(decoding: Array(s.utf16)[offset..<(offset + n)], as: UTF16.self), style: style)
            }
        }
    }

    public private(set) var steps: [Step] = []
    public init() {}

    public mutating func add(_ step: Step) {
        guard step.length > 0 else { return }
        switch (steps.last, step) {
        case (.keep(let a, let s, nil)?, .keep(let b, let t, nil)) where s == t: steps[steps.count - 1] = .keep(a + b, style: s, line: nil)
        case (.drop(let a)?, .drop(let b)): steps[steps.count - 1] = .drop(a + b)
        case (.text(let a, let s)?, .text(let b, let t)) where s == t: steps[steps.count - 1] = .text(a + b, style: s)
        case (.drop?, _) where step.isInsert:
            // Inserts go before deletes, so that equal edits are always written the same way.
            let last = steps.removeLast()
            add(step)
            steps.append(last)
        default: steps.append(step)
        }
    }

    public var isNothing: Bool {
        steps.allSatisfy { if case .keep(_, nil, nil) = $0 { return true } else { return false } }
    }

    /// Length of script this edit expects.
    public var baseLength: Int { steps.reduce(0) { $0 + ($1.isInsert ? 0 : $1.length) } }

    /// Bad numbers from a broken or hostile sender must never reach the script.
    public func fits(_ doc: LinearDoc) -> Bool {
        var at = 0
        for step in steps {
            switch step {
            case .keep(let n, let style, let line):
                guard n > 0, n <= doc.count - at, style ?? 0 < 8 else { return false }
                if line != nil, n != 1 || doc.units[at] != 10 { return false }
                at += n
            case .drop(let n):
                guard n > 0, n <= doc.count - at else { return false }
                at += n
            case .text(let s, let style):
                guard style < 8, !s.utf16.contains(where: { [10, 13, 0x85, 0x2029].contains($0) }) else { return false }
            case .line: break
            }
        }
        if at < doc.count { return true }
        if case .keep? = steps.last(where: { !$0.isInsert }) { return steps.last?.isInsert != true }
        return false // the closing "\n" has to stay, and stay last
    }

    // MARK: Applying

    public func applied(to doc: LinearDoc) -> LinearDoc {
        var out = LinearDoc([])
        out.units = []; out.styles = []; out.lines = []
        out.units.reserveCapacity(doc.count + 64)
        out.styles.reserveCapacity(doc.count + 64)
        var at = 0, line = 0
        func breaks(_ r: Range<Int>) -> Int { doc.units[r].reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
        func keep(_ n: Int, _ style: UInt8?, _ meta: LineMeta?) {
            let r = at..<(at + n), b = breaks(r)
            out.units += doc.units[r]
            if let style { out.styles += doc.units[r].map { $0 == 10 ? 0 : style } } else { out.styles += doc.styles[r] }
            if let meta { out.lines.append(meta) } else { out.lines += doc.lines[line..<(line + b)] }
            at += n
            line += b
        }
        for step in steps {
            switch step {
            case .keep(let n, let style, let meta): keep(n, style, meta)
            case .drop(let n):
                line += breaks(at..<(at + n))
                at += n
            case .text(let s, let style):
                out.units += Array(s.utf16)
                out.styles += [UInt8](repeating: style, count: s.utf16.count)
            case .line(let meta):
                out.units.append(10); out.styles.append(0); out.lines.append(meta)
            }
        }
        if at < doc.count { keep(doc.count - at, nil, nil) }
        return out
    }

    /// The edit that takes the result back to `doc`.
    public func inverted(_ doc: LinearDoc) -> Delta {
        var out = Delta()
        var at = 0, line = 0
        func restore(_ range: Range<Int>, _ make: (Range<Int>) -> Step, _ meta: (LineMeta) -> Step) {
            var from = range.lowerBound
            while from < range.upperBound {
                if doc.units[from] == 10 {
                    out.add(meta(doc.lines[line]))
                    line += 1
                    from += 1
                    continue
                }
                var to = from
                while to < range.upperBound, doc.units[to] != 10, doc.styles[to] == doc.styles[from] { to += 1 }
                out.add(make(from..<to))
                from = to
            }
        }
        for step in steps {
            switch step {
            case .text, .line: out.add(.drop(step.length))
            case .drop(let n):
                restore(at..<(at + n), { .text(String(decoding: doc.units[$0], as: UTF16.self), style: doc.styles[$0.lowerBound]) }, { .line($0) })
                at += n
            case .keep(let n, let style, let meta):
                if style != nil || meta != nil {
                    restore(at..<(at + n), { .keep($0.count, style: style == nil ? nil : doc.styles[$0.lowerBound], line: nil) },
                            { .keep(1, style: nil, line: meta == nil ? nil : $0) })
                } else {
                    line += doc.units[at..<(at + n)].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
                    out.add(step)
                }
                at += n
            }
        }
        return out
    }

    // MARK: Combining

    private struct Reader {
        let steps: [Step]
        var i = 0, offset = 0
        init(_ d: Delta) { steps = d.steps }
        var isDone: Bool { i >= steps.count }
        var isInsert: Bool { !isDone && steps[i].isInsert }
        var isDrop: Bool { if !isDone, case .drop = steps[i] { return true } else { return false } }
        /// Past its last step, an edit keeps everything.
        var remaining: Int { isDone ? .max : steps[i].length - offset }
        mutating func next(_ n: Int) -> Step {
            guard !isDone else { return .keep(n, style: nil, line: nil) }
            let s = steps[i].slice(offset, n)
            offset += n
            if offset == steps[i].length { i += 1; offset = 0 }
            return s
        }
    }

    /// Rewrites this edit to apply after `other`, when both were made to the same script.
    /// `wins` settles ties: whose insert goes first at one spot, and whose formatting stays.
    public func transformed(over other: Delta, wins: Bool) -> Delta {
        var a = Reader(self), b = Reader(other), out = Delta()
        while !a.isDone {
            if a.isInsert, wins || !b.isInsert { out.add(a.next(a.remaining)); continue }
            if b.isInsert { out.add(.keep(b.next(b.remaining).length, style: nil, line: nil)); continue }
            let n = min(a.remaining, b.remaining)
            let x = a.next(n), y = b.next(n)
            if case .drop = y { continue }
            guard case .keep(_, let style, let line) = x else { out.add(x); continue }
            var otherStyle: UInt8?, otherLine: LineMeta?
            if case .keep(_, let s, let l) = y { otherStyle = s; otherLine = l }
            out.add(.keep(n, style: !wins && otherStyle != nil ? nil : style, line: !wins && otherLine != nil ? nil : line))
        }
        return out
    }

    /// One edit that does this and then `next`.
    public func followed(by next: Delta) -> Delta {
        var a = Reader(self), b = Reader(next), out = Delta()
        while !a.isDone || !b.isDone {
            if b.isInsert { out.add(b.next(b.remaining)); continue }
            if a.isDrop { out.add(a.next(a.remaining)); continue }
            let n = min(a.remaining, b.remaining)
            let x = a.next(n), y = b.next(n)
            switch (x, y) {
            case (.keep, .drop): out.add(y)
            case (_, .drop): break // added and removed again
            case (.keep(_, let s, let l), .keep(_, let t, let m)): out.add(.keep(n, style: t ?? s, line: m ?? l))
            case (.text(let text, let s), .keep(_, let t, _)): out.add(.text(text, style: t ?? s))
            case (.line(let l), .keep(_, _, let m)): out.add(.line(m ?? l))
            default: break
            }
        }
        return out
    }

    /// Where a position ends up after this edit.
    public func map(_ position: Int, stayBefore: Bool = false) -> Int {
        var at = 0, new = 0
        for step in steps {
            if step.isInsert {
                if at < position || (at == position && !stayBefore) { new += step.length }
                continue
            }
            if at >= position { continue }
            let n = min(step.length, position - at)
            if case .keep = step { new += n }
            at += step.length
        }
        return new + max(0, position - at)
    }

    /// Just after the last thing this edit changed.
    public var end: Int? {
        var at = 0, found: Int?
        for step in steps {
            switch step {
            case .keep(let n, let s, let l):
                at += n
                if s != nil || l != nil { found = at }
            case .drop: found = at
            default: at += step.length; found = at
            }
        }
        return found
    }

    // MARK: Finding what changed

    public static func between(_ old: LinearDoc, _ new: LinearDoc) -> Delta {
        // The closing "\n" is common to both and never counted as part of a change.
        let limit = min(old.count, new.count) - 1
        var head = 0
        while head < limit, old.units[head] == new.units[head] { head += 1 }
        var tail = 1
        while tail - 1 < limit - head, old.units[old.count - tail - 1] == new.units[new.count - tail - 1] { tail += 1 }
        // Never cut an emoji in half.
        if head > 0, (0xD800...0xDBFF).contains(old.units[head - 1]) { head -= 1 }
        if (0xDC00...0xDFFF).contains(old.units[old.count - tail]) { tail -= 1 }

        var out = Delta()
        var oldLine = 0, newLine = 0
        func same(_ n: Int, _ o: Int, _ w: Int) {
            var i = 0
            while i < n {
                if old.units[o + i] == 10 {
                    out.add(.keep(1, style: nil, line: old.lines[oldLine] == new.lines[newLine] ? nil : new.lines[newLine]))
                    oldLine += 1; newLine += 1; i += 1
                    continue
                }
                var j = i
                let a = old.styles[o + i], b = new.styles[w + i]
                while j < n, old.units[o + j] != 10, old.styles[o + j] == a, new.styles[w + j] == b { j += 1 }
                out.add(.keep(j - i, style: a == b ? nil : b, line: nil))
                i = j
            }
        }
        same(head, 0, 0)
        var i = head
        while i < new.count - tail {
            if new.units[i] == 10 {
                out.add(.line(new.lines[newLine]))
                newLine += 1; i += 1
                continue
            }
            var j = i
            while j < new.count - tail, new.units[j] != 10, new.styles[j] == new.styles[i] { j += 1 }
            out.add(.text(String(decoding: new.units[i..<j], as: UTF16.self), style: new.styles[i]))
            i = j
        }
        let removed = old.count - tail - head
        oldLine += old.units[head..<(old.count - tail)].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        out.add(.drop(removed))
        same(tail, old.count - tail, new.count - tail)
        return out
    }
}
