import AppKit
import PDFKit
import Vision

/// Rebuilds an editable script from a PDF.
///
/// A PDF only says where each letter sits. Screenplays put each kind of paragraph in its own column, so
/// the columns are measured from the script itself and the paragraphs worked out from them.
public enum PDFImport {
    public struct Result {
        public var script: Script
        /// Pages that were pictures and had to be read by text recognition.
        public var scannedPages = 0
        /// True when macOS's better text recognition wasn't available and the simpler one was used.
        public var isRoughScan = false
        /// Pages where no text could be found.
        public var emptyPages = 0
        /// False when there were no scenes or speeches to be found.
        public var looksLikeScript = true
    }

    public enum ImportError: LocalizedError {
        case unreadable, locked, noText, cancelled
        public var errorDescription: String? {
            switch self {
            case .unreadable: return "This file isn’t a PDF that can be read."
            case .locked: return "This PDF is locked with a password. Open it in Preview, export a copy without the password, and import that."
            case .noText: return "No text could be found in this PDF."
            case .cancelled: return "The import was cancelled."
            }
        }
    }

    // MARK: Words on the page

    struct Word {
        var text: String
        var style: TextStyle
        var x: Double, right: Double
        /// Middle of the line, measured down from the top of the page.
        var y: Double
    }

    struct Row {
        var page: Int
        var y: Double
        var words: [Word]
        var number: String?
        var x: Double { words.first?.x ?? 0 }
        var right: Double { words.last?.right ?? 0 }
        var text: String { words.map(\.text).joined(separator: " ") }
    }

    struct Sheet {
        var width: Double, height: Double
        var words: [Word]
        var scanned = false
    }

    /// `progress` is told how far along the import is, from 0 to 1, and returns false to stop.
    public static func read(_ data: Data, progress: (Double) -> Bool = { _ in true }) throws -> Result {
        guard let pdf = PDFDocument(data: data) else { throw ImportError.unreadable }
        if pdf.isLocked { throw ImportError.locked }
        var sheets: [Sheet] = [], pictures: [Int] = []
        for n in 0..<pdf.pageCount {
            guard progress(0.3 * Double(n) / Double(pdf.pageCount)) else { throw ImportError.cancelled }
            autoreleasepool {
                let sheet = pdf.page(at: n).map(words) ?? Sheet(width: 612, height: 792, words: [])
                if !isReadable(sheet.words) { pictures.append(n) }
                sheets.append(sheet)
            }
        }
        // Drawing pages isn't safe on several threads at once, but recognising them is, and is the slow part.
        let batch = 4
        var level = VNRequestTextRecognitionLevel.accurate, isRough = false
        if let first = pictures.lazy.compactMap({ n in pdf.page(at: n).flatMap(picture) }).first {
            switch try isAccurateReady(first, progress: { progress(0.3) }) {
            case true: break
            case false: level = .fast; isRough = true
            }
        }
        for start in stride(from: 0, to: pictures.count, by: batch) {
            guard progress(0.3 + 0.65 * Double(start) / Double(pictures.count)) else { throw ImportError.cancelled }
            autoreleasepool {
                let pages = Array(pictures[start..<min(start + batch, pictures.count)])
                let images = pages.map { pdf.page(at: $0).flatMap(picture) }
                var found = [[Word]](repeating: [], count: pages.count)
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: pages.count) { i in
                    guard let image = images[i] else { return }
                    let size = sheets[pages[i]]
                    var words = recognise(image, width: size.width, height: size.height, level: level), fellBack = false
                    if words == nil, level == .accurate {
                        words = recognise(image, width: size.width, height: size.height, level: .fast)
                        fellBack = true
                    }
                    lock.withLock {
                        found[i] = words ?? []
                        isRough = isRough || fellBack
                    }
                }
                for (i, n) in pages.enumerated() where !found[i].isEmpty {
                    sheets[n].words = found[i]
                    sheets[n].scanned = true
                }
            }
        }
        guard sheets.contains(where: { !$0.words.isEmpty }) else { throw ImportError.noText }
        var result = Reader(sheets).result()
        result.scannedPages = sheets.filter(\.scanned).count
        result.isRoughScan = isRough
        result.emptyPages = sheets.filter(\.words.isEmpty).count
        _ = progress(1)
        return result
    }

    private static func words(_ page: PDFPage) -> Sheet {
        let box = page.bounds(for: .cropBox)
        var sheet = Sheet(width: box.width, height: box.height, words: [])
        guard page.rotation == 0, let string = page.string as NSString?, string.length > 0 else { return sheet }
        let styled = page.attributedString
        var letters: [Word] = []
        var i = 0
        while i < string.length {
            let range = string.rangeOfComposedCharacterSequence(at: i)
            i = NSMaxRange(range)
            let text = string.substring(with: range)
            // characterBounds(at:) is off by one more place after every line. A selection isn't.
            guard !text.allSatisfy(\.isWhitespace), text != "\u{0}", let r = page.selection(for: range)?.bounds(for: page), r.width > 0 else { continue }
            var style: TextStyle = []
            if let styled, range.location < styled.length,
               let font = styled.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont {
                let name = font.fontName.lowercased(), traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.bold) || name.contains("bold") { style.insert(.bold) }
                if traits.contains(.italic) || name.contains("oblique") || name.contains("italic") { style.insert(.italic) }
            }
            letters.append(Word(text: text, style: style, x: r.minX - box.minX, right: r.maxX - box.minX, y: box.maxY - r.midY))
        }
        for row in rows(letters, page: 0) {
            var current: Word?
            for letter in row.words {
                guard var word = current else { current = letter; continue }
                let width = letter.right - letter.x
                if letter.text == word.text.suffix(1), letter.x - (word.right - width) < width * 0.3 { continue } // bold faked by printing twice
                if letter.x - word.right > width * 0.3 || letter.style != word.style {
                    sheet.words.append(word)
                    current = letter
                    // Styles can change inside a word; the overlap marks the two parts as touching.
                    if letter.x - word.right <= width * 0.3 { current!.x = word.right }
                } else {
                    word.text += letter.text
                    word.right = letter.right
                    current = word
                }
            }
            if let current { sheet.words.append(current) }
        }
        return sheet
    }

    private static func isReadable(_ words: [Word]) -> Bool {
        let all = words.flatMap { $0.text.unicodeScalars }
        guard all.count > 3 else { return false }
        // Fonts without a proper character map come out as symbols from the private area.
        let odd = all.filter { $0.properties.generalCategory == .privateUse || $0.properties.generalCategory == .control || $0 == "\u{FFFD}" }
        return odd.count * 5 < all.count
    }

    private static func picture(_ page: PDFPage) -> CGImage? {
        let turned = page.rotation % 180 != 0
        let box = page.bounds(for: .cropBox), scale = 2.8
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: c)
        // A blank page has nothing to recognise, and recognition can be slow to start.
        guard let data = c.data else { return nil }
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: c.bytesPerRow * c.height)
        var darkest: UInt8 = 255, lightest: UInt8 = 0
        for y in 0..<c.height {
            for x in 0..<c.width {
                let p = pixels[y * c.bytesPerRow + x]
                darkest = min(darkest, p); lightest = max(lightest, p)
            }
        }
        return lightest - darkest < 24 ? nil : c.makeImage()
    }

    /// The better recognition depends on a system service that can be busy for a long time. This waits
    /// a reasonable while for it to read one page.
    private static func isAccurateReady(_ image: CGImage, progress: () -> Bool) throws -> Bool {
        let finished = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var isReady = false
        Thread.detachNewThread {
            let ok = recognise(image, width: 1, height: 1, level: .accurate) != nil
            lock.withLock { isReady = ok }
            finished.signal()
        }
        for _ in 0..<80 {
            if finished.wait(timeout: .now() + 0.25) == .success { return lock.withLock { isReady } }
            guard progress() else { throw ImportError.cancelled }
        }
        return false
    }

    /// Nil if recognition failed, which is different from finding nothing.
    private static func recognise(_ image: CGImage, width: Double, height: Double, level: VNRequestTextRecognitionLevel) -> [Word]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.customWords = ["INT.", "EXT.", "(CONT'D)", "(MORE)", "(V.O.)", "(O.S.)"]
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        return (request.results ?? []).flatMap { line -> [Word] in
            guard let best = line.topCandidates(1).first else { return [] }
            let s = best.string, box = line.boundingBox
            // The line's own box is steadier than its words', so words are placed in proportion along it.
            let each = box.width / Double(max(s.count, 1))
            var out: [Word] = [], at = 0
            for part in s.split(separator: " ", omittingEmptySubsequences: false) {
                if !part.isEmpty {
                    out.append(Word(text: String(part), style: [], x: (box.minX + each * Double(at)) * width,
                                    right: (box.minX + each * Double(at + part.count)) * width, y: (1 - box.midY) * height))
                }
                at += part.count + 1
            }
            return out
        }
    }

    static func rows(_ words: [Word], page: Int) -> [Row] {
        var out: [Row] = []
        for word in words.sorted(by: { $0.y < $1.y }) {
            if let last = out.last, word.y - last.y < 4 { out[out.count - 1].words.append(word) } else { out.append(Row(page: page, y: word.y, words: [word])) }
        }
        for i in out.indices { out[i].words.sort { $0.x < $1.x } }
        return out
    }
}

/// Works out what each line is.
private struct Reader {
    typealias Row = PDFImport.Row
    typealias Word = PDFImport.Word

    let sheets: [PDFImport.Sheet]
    let isScanned: Bool
    /// Width of a character, and distance between lines.
    var em = 7.2, lead = 12.0
    /// Left edges of action and dialogue.
    var body = 108.0, speech = 180.0
    /// Distance between lines of dialogue, which some formats double.
    var speechLead = 12.0
    var rows: [Row] = []
    var title = TitlePage()

    init(_ sheets: [PDFImport.Sheet]) {
        self.sheets = sheets
        isScanned = sheets.contains(where: \.scanned)
        rows = sheets.enumerated().flatMap { PDFImport.rows($1.words, page: $0) }
        let words = sheets.flatMap(\.words).filter { $0.text.count > 2 }
        em = Self.middle(words.map { ($0.right - $0.x) / Double($0.text.count) }) ?? em
        // The closest spacing that turns up often. In a script of short speeches, blank lines are more common.
        let spaces = gaps(rows).filter { $0 > em }
        if let tight = spaces.sorted().first(where: { g in spaces.filter { abs($0 - g) <= 1 }.count * 12 >= spaces.count }) {
            lead = Self.middle(spaces.filter { abs($0 - tight) <= 1.5 })!
        }
        dropFurniture()
        measure()
        takeTitlePage()
    }

    // MARK: Measuring

    private static func middle(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }

    /// The most common value, to within a step.
    private static func common(_ v: [Double], step: Double) -> Double? {
        let groups = Dictionary(grouping: v) { Int(($0 / step).rounded()) }
        guard let top = groups.max(by: { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) })?.key else { return nil }
        return middle(v.filter { abs($0 - Double(top) * step) <= step })
    }

    private func gaps(_ rows: [Row]) -> [Double] {
        zip(rows, rows.dropFirst()).compactMap { $0.page == $1.page && $1.y - $0.y < 40 ? $1.y - $0.y : nil }
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    private static let sceneNumber = #"^[A-Z]{0,2}\d{1,4}[A-Z]{0,3}\.?$"#
    private static let heading = #"^(INT|EXT|EST|I/E|E/I)(\.|/|\b)"#

    /// "THE WOODS - NIGHT" is a heading without INT. or EXT.
    private static let headingTime = #"\s[-–—]+\s*((THE |AN)?(NEXT|SAME|OTHER) )?(DAY|NIGHT|MORNING|EVENING|AFTERNOON|DAWN|DUSK|SUNSET|SUNRISE|LATER|CONTINUOUS|MOMENTS LATER|SAME|SAME TIME)\.?$"#

    private static func isUpper(_ s: String) -> Bool {
        let letters = s.unicodeScalars.filter { $0.properties.isAlphabetic }
        guard !letters.isEmpty else { return false }
        return Double(letters.filter { $0.properties.isLowercase }.count) <= 0.12 * Double(letters.count)
    }

    /// A cue without "(V.O.)" and the like.
    private static func name(_ s: String) -> String {
        String(s.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces)
    }

    private func isCue(_ s: String) -> Bool {
        let name = Self.name(s)
        return !name.isEmpty && name.count < 40 && Self.isUpper(name) && !Self.matches(name, #"[!?]$|TO:$"#) && !Self.matches(name, Self.heading)
    }

    // MARK: Cleaning up

    /// Page numbers, running headers, "CONTINUED" lines, scene numbers in the margins and revision stars.
    private mutating func dropFurniture() {
        func height(_ r: Row) -> Double { sheets[r.page].height }
        func key(_ r: Row) -> String { r.text.lowercased().replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression) }
        func isEdge(_ r: Row) -> Bool { r.y < height(r) * 0.093 || r.y > height(r) * 0.915 }
        let edges = Dictionary(grouping: rows.filter(isEdge), by: key).mapValues { Set($0.map(\.page)).count }
        let often = max(3, sheets.count / 4)
        rows.removeAll { r in
            guard isEdge(r) else { return false }
            if edges[key(r)]! >= often { return true }
            if Self.matches(r.text, #"^[-–—\s(]*(?i:page\s*)?\d{1,4}[A-Z]?[-–—.\s)]*$"#) { return true }
            return r.y < height(r) * 0.08 && r.right > sheets[r.page].width * 0.75 && Self.matches(r.text, #"\s\d{1,3}[A-Z]?\.?$"#)
        }

        let lefts = rows.compactMap { r -> Double? in
            for i in 0..<min(2, r.words.count) where Self.matches(r.words[i].text, Self.heading) {
                if i == 1, !Self.matches(r.words[0].text, Self.sceneNumber) { return nil }
                return r.words[i].x
            }
            return nil
        }
        // Without any scenes, the leftmost edge that a fair share of lines begin at.
        let starts = Dictionary(grouping: rows, by: { Int(($0.x / em).rounded()) })
        body = Self.common(lefts, step: em) ?? starts.filter { $0.value.count * 12 >= rows.count }.keys.min().map { Double($0) * em } ?? 108

        for i in rows.indices {
            while rows[i].words.count > 1, let last = rows[i].words.last, last.text.allSatisfy({ $0 == "*" }),
                  last.x - rows[i].words[rows[i].words.count - 2].right > em * 1.5 { rows[i].words.removeLast() }
            guard let first = rows[i].words.first else { continue }
            if first.x < body - em * 1.5, Self.matches(first.text, Self.sceneNumber) {
                rows[i].number = first.text.trimmingCharacters(in: ["."])
                rows[i].words.removeFirst()
            }
            if let last = rows[i].words.last, last.x > body + em * 56, Self.matches(last.text, Self.sceneNumber),
               rows[i].number == last.text.trimmingCharacters(in: ["."]) || rows[i].words.count == 1
                || last.x - rows[i].words[rows[i].words.count - 2].right > em * 2.5 {
                rows[i].number = rows[i].number ?? last.text.trimmingCharacters(in: ["."])
                rows[i].words.removeLast()
            }
        }
        rows.removeAll { $0.words.isEmpty || Self.matches($0.text.uppercased(), #"^\(?CONTINUED:?\)?:?\s*(\(\d+\))?$"#) || $0.text.allSatisfy { $0 == "*" } }
    }

    private mutating func measure() {
        // Pages can sit a little to one side of each other, above all in scans.
        for (page, sheet) in sheets.enumerated() {
            let near = rows.filter { $0.page == page && abs($0.x - body) < em * 2.5 }.map { $0.x - body }
            guard sheet.scanned, near.count > 2, let shift = Self.middle(near) else { continue }
            for i in rows.indices where rows[i].page == page {
                for w in rows[i].words.indices { rows[i].words[w].x -= shift; rows[i].words[w].right -= shift }
            }
        }
        var lines: [Double] = []
        for (a, b) in zip(rows, rows.dropFirst()) where a.page == b.page && b.y - a.y < lead * 2.3 {
            if a.x > body + em * 9, isCue(a.text), !b.text.hasPrefix("("), b.x > body + em * 4, b.x < a.x + em { lines.append(b.x) }
        }
        speech = Self.common(lines, step: em) ?? body + em * 10
        let column = rows.filter { abs($0.x - speech) < em }
        speechLead = Self.common(gaps(column).filter { $0 < lead * 2.3 }, step: 1) ?? lead
    }

    // MARK: Title page

    private mutating func takeTitlePage() {
        guard sheets.count > 1 else { return }
        let page = rows.filter { $0.page == 0 }
        guard !page.isEmpty, page.count < 30,
              !page.contains(where: { $0.number != nil || Self.matches($0.text, Self.heading) || Self.matches($0.text, #"^FADE IN"#) }) else { return }
        let width = sheets[0].width, height = sheets[0].height
        rows.removeAll { $0.page == 0 }

        /// Lines that belong together, split where a row has a left and a right part.
        var middle: [[String]] = [], left: [String] = [], right: [String] = []
        var previous: Row?
        for row in page {
            var parts: [[Word]] = [[]]
            for w in row.words {
                if let last = parts.last?.last, w.x - last.right > em * 5 { parts.append([]) }
                parts[parts.count - 1].append(w)
            }
            for part in parts {
                let r = Row(page: 0, y: row.y, words: part), text = string(r.words)
                let centered = abs((r.x + r.right) / 2 - width / 2) < em * 6
                if centered, parts.count == 1, row.y < height * 0.72 {
                    if let previous, row.y - previous.y < lead * 1.6, !middle.isEmpty { middle[middle.count - 1].append(text) } else { middle.append([text]) }
                    previous = row
                } else if r.x > width / 2 - em { right.append(text) } else { left.append(text) }
            }
        }
        let credit = #"^(?i)(written|screenplay|teleplay|story|script|created|adapted|adaptation|by\b|an? original)"#
        // A credit and a name are often on neighbouring lines, or on one: "Written by Pat Lee".
        var blocks: [[String]] = []
        for block in middle {
            if let i = block.dropFirst().firstIndex(where: { Self.matches($0, credit) }) {
                blocks.append(Array(block[..<i])); blocks.append(Array(block[i...]))
            } else { blocks.append(block) }
        }
        if !blocks.isEmpty, !Self.matches(blocks[0][0], credit) { title["Title"] = blocks.removeFirst().joined(separator: "\n") }
        var wantsName = false, rest: [String] = []
        for block in blocks {
            if Self.matches(block[0], #"^(?i)(based|from the|inspired)"#) {
                title["Source"] = [title["Source"], block.joined(separator: "\n")].filter { !$0.isEmpty }.joined(separator: "\n")
            } else if Self.matches(block[0], credit), title["Credit"].isEmpty {
                let parts = block[0].components(separatedBy: " by ")
                if block.count == 1, parts.count == 2, !parts[1].isEmpty {
                    title["Credit"] = parts[0] + " by"
                    title["Author"] = parts[1]
                } else {
                    title["Credit"] = block[0]
                    title["Author"] = block.dropFirst().joined(separator: "\n")
                    wantsName = block.count == 1
                }
            } else if wantsName || (title["Author"].isEmpty && title["Credit"].isEmpty && !block[0].contains(where: \.isNumber)) {
                title["Author"] = block.joined(separator: "\n")
                wantsName = false
            } else { rest += block }
        }
        let date = #"\d{1,4}[/.-]\d{1,2}[/.-]\d{1,4}|(?i)(january|february|march|april|may|june|july|august|september|october|november|december|draft|revis)"#
        for text in right + rest {
            if Self.matches(text, date) { title["Draft date"] = [title["Draft date"], text].filter { !$0.isEmpty }.joined(separator: "\n") } else { left.append(text) }
        }
        title["Contact"] = left.joined(separator: "\n")
    }

    // MARK: Putting paragraphs together

    private func string(_ words: [Word]) -> String { runs(words).map(\.text).joined() }

    private func runs(_ words: [Word]) -> [Run] {
        var out: [Run] = []
        for (i, w) in words.enumerated() {
            if i > 0 {
                let before = words[i - 1], gap = w.x - before.right
                if gap > 0.001 {
                    let isStop = before.text.last.map { ".?!:".contains($0) } ?? false
                    let two = isStop && !isScanned && gap > em * 1.6
                    out.append(Run(two ? "  " : " ", before.style == w.style ? w.style : []))
                }
            }
            out.append(Run(w.text, w.style))
        }
        return Run.merged(out)
    }

    /// Splits a row where two speeches sit side by side, when that is what follows.
    private func dualBlock(at i: Int) -> (first: [Row], second: [Row], end: Int)? {
        let row = rows[i]
        guard let cut = row.words.indices.dropFirst().first(where: { row.words[$0].x - row.words[$0 - 1].right > em * 5 }) else { return nil }
        let a = Array(row.words[..<cut]), b = Array(row.words[cut...])
        guard isCue(string(a)), isCue(string(b)), row.number == nil, b[0].x > body + em * 25 else { return nil }
        var end = i + 1
        while end < rows.count, rows[end].page == row.page, rows[end].y - rows[end - 1].y < lead * 1.5 { end += 1 }
        guard end > i + 1 else { return nil }
        // The gutter is the widest strip between the two names that no word crosses.
        let covered = rows[i..<end].flatMap(\.words).sorted { $0.x < $1.x }
        var reach = a[0].x, gutter = (width: 0.0, middle: 0.0)
        for w in covered {
            if w.x > b[0].x + 0.1 { break }
            if w.x - reach > gutter.width, w.x > a[0].x { gutter = (w.x - reach, (w.x + reach) / 2) }
            reach = max(reach, w.right)
        }
        guard gutter.width > em * 1.2 else { return nil }
        func side(_ keep: (Word) -> Bool) -> [Row] {
            rows[i..<end].compactMap { r in
                let words = r.words.filter(keep)
                return words.isEmpty ? nil : Row(page: r.page, y: r.y, words: words)
            }
        }
        let first = side { $0.x < gutter.middle }, second = side { $0.x > gutter.middle }
        return first.count > 1 && second.count > 1 ? (first, second, end) : nil
    }

    func result() -> PDFImport.Result {
        struct Line { var kind: ElementKind; var row: Row; var startsNew: Bool; var dual = false }
        var lines: [Line] = []
        /// Whose speech is open, and whether a parenthetical in it is.
        var speaker: String?, inBrackets = false
        /// Set by "(MORE)": the same name at the top of the next page isn't a new cue.
        var continues: String?

        func speechLine(_ r: Row, column: Double, afterGap: Bool) {
            let text = r.text
            if !inBrackets, text.hasPrefix("("), r.x > column + em || Self.matches(text, #"^\([^)]*\)$"#) {
                lines.append(Line(kind: .parenthetical, row: r, startsNew: true))
                inBrackets = !text.contains(")")
            } else if inBrackets {
                lines.append(Line(kind: .parenthetical, row: r, startsNew: false))
                inBrackets = !text.contains(")")
            } else {
                lines.append(Line(kind: .dialogue, row: r, startsNew: afterGap || lines.last?.kind != .dialogue))
            }
        }

        var i = 0
        while i < rows.count {
            let r = rows[i], text = r.text, rel = r.x - body
            let above = i > 0 && rows[i - 1].page == r.page ? r.y - rows[i - 1].y : nil
            let next = i + 1 < rows.count && rows[i + 1].page == r.page ? rows[i + 1] : nil
            /// A blank line above. The top of a page says nothing either way.
            let gap = above.map { $0 > lead * 1.5 } ?? false

            if let block = dualBlock(at: i) {
                for (n, side) in [block.first, block.second].enumerated() {
                    lines.append(Line(kind: .character, row: side[0], startsNew: true, dual: n == 1))
                    inBrackets = false
                    let column = side.dropFirst().map(\.x).min()!
                    for row in side.dropFirst() { speechLine(row, column: column, afterGap: false) }
                }
                speaker = nil
                i = block.end
                continue
            }
            i += 1

            if Self.matches(text.uppercased(), #"^\(\s*MORE\s*\)$"#), rel > em * 4 {
                continues = speaker
                continue
            }
            if (abs(rel) < em * 2.5 || r.number != nil) && Self.isUpper(text),
               Self.matches(text, Self.heading) || r.number != nil || (gap || above == nil) && Self.matches(text, Self.headingTime) {
                lines.append(Line(kind: .sceneHeading, row: r, startsNew: true))
                speaker = nil; inBrackets = false; continues = nil
                continue
            }
            if let last = lines.last, last.kind == .sceneHeading, !gap, last.row.page == r.page, abs(rel) < em * 2.5, Self.isUpper(text) {
                lines.append(Line(kind: .sceneHeading, row: r, startsNew: false))
                continue
            }
            let isUpper = Self.isUpper(text)
            if isUpper, gap || above == nil, Self.matches(text, #"\bTO:$"#) || (rel > em * 30 && Self.matches(text, #"^(FADE|CUT|DISSOLVE|SMASH|MATCH|WIPE|END)\b.*[:.]?$"#)),
               next.map({ $0.y - r.y > lead * 1.5 }) ?? true {
                lines.append(Line(kind: .transition, row: r, startsNew: true))
                speaker = nil; inBrackets = false
                continue
            }
            if !inBrackets, isCue(text), r.x > speech + em * 2, let next, next.y - r.y < max(lead, speechLead) * 1.6,
               next.x > speech - em * 2.5, next.x < r.x + em * 6, !(speaker != nil && above.map { $0 < lead * 1.5 } ?? false) {
                let name = Self.name(text)
                if let was = continues, was == name { continues = nil; continue }
                continues = nil
                lines.append(Line(kind: .character, row: r, startsNew: true))
                speaker = name
                continue
            }
            let isBlank = above.map { $0 > max(lead, speechLead) * 1.5 } ?? false
            if speaker != nil, r.x > speech - em * 2.5, !isBlank || abs(r.x - speech) < em * 1.5 || inBrackets {
                speechLine(r, column: speech, afterGap: isBlank)
                continue
            }
            speaker = nil; inBrackets = false; continues = nil

            let center = (r.x + r.right) / 2, page = sheets[r.page].width / 2
            if rel > em * 6, abs(center - page) < em * 2 || abs(center - (body + em * 30)) < em * 2 {
                lines.append(Line(kind: .centered, row: r, startsNew: true))
                continue
            }
            var joins = lines.last?.kind == .action && !gap
            if joins, above == nil, let last = lines.last {
                // Carried over from the last page only if the sentence was left hanging.
                let ended = last.row.text.last.map { ".!?:\"”’)—-*".contains($0) } ?? true
                joins = !ended && (text.first?.isLowercase ?? false)
            }
            lines.append(Line(kind: .action, row: r, startsNew: !joins))
        }

        // How far each kind of line reaches, to tell a wrapped line from one that was ended on purpose.
        let reach = Dictionary(grouping: lines, by: \.kind).mapValues { group in
            group.map(\.row.right).sorted()[Int(Double(group.count - 1) * 0.98)]
        }
        var elements: [Element] = []
        var previous: Line?
        for line in lines {
            let runs = self.runs(line.row.words)
            if line.startsNew || elements.isEmpty {
                elements.append(Element(line.kind, runs: runs, dual: line.dual, sceneNumber: line.kind == .sceneHeading ? line.row.number : nil))
            } else {
                var joint = " "
                if let last = previous?.row.words.last?.text, last.count > 1, last.hasSuffix("-"), !last.hasSuffix("--") { joint = "" }
                else if !isScanned, line.kind == .action || line.kind == .dialogue, let previous, previous.row.page == line.row.page, let first = line.row.words.first,
                   previous.row.right + em * Double(first.text.count + 1) < reach[line.kind]! - em * 3 { joint = "\n" }
                elements[elements.count - 1].runs = Run.merged(elements[elements.count - 1].runs + [Run(joint)] + runs)
            }
            previous = line
        }
        for i in elements.indices {
            if elements[i].kind == .character, elements[i].text.contains("’") {
                elements[i].runs = elements[i].runs.map { Run($0.text.replacingOccurrences(of: "’", with: "'"), $0.style) }
            }
        }
        let known = elements.contains { $0.kind == .sceneHeading || $0.kind == .character }
        return PDFImport.Result(script: Script(titlePage: title, elements: elements), looksLikeScript: known)
    }
}
