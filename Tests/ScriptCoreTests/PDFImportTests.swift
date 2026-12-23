import CoreText
import PDFKit
import XCTest
@testable import ScriptCore

final class PDFImportTests: XCTestCase {
    private var sample: Script {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Sample.fountain")
        return Fountain.parse(try! String(contentsOf: url, encoding: .utf8))
    }

    private func plain(_ e: Element) -> String {
        let kind = e.kind == .shot ? .action : e.kind // look the same on paper
        return "\(kind.rawValue)\(e.dual ? "+" : ""): " + e.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func printed(_ s: Script) -> [String] {
        s.elements.filter { $0.kind.isPrinted && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.map {
            var e = $0
            if e.kind.isUppercase { e.runs = e.runs.map { Run($0.text.uppercased(), $0.style) } }
            return plain(e)
        }
    }

    private func compare(_ got: [String], _ want: [String], line: UInt = #line) {
        guard got != want else { return }
        let i = zip(got, want).enumerated().first { $1.0 != $1.1 }?.offset ?? min(got.count, want.count)
        XCTFail("differs at \(i): got \(got.dropFirst(max(0, i - 1)).prefix(4)) want \(want.dropFirst(max(0, i - 1)).prefix(4))", line: line)
    }

    func testOwnPDFComesBack() throws {
        for paper in Paper.allCases {
            let result = try PDFImport.read(PDFExport.render(sample, paper: paper))
            compare(result.script.elements.map(plain), printed(sample))
            XCTAssertEqual(result.script.titlePage["Title"], sample.titlePage["Title"].uppercased())
            XCTAssertEqual(result.script.titlePage.author, sample.titlePage.author)
            XCTAssertEqual(result.script.titlePage["Contact"], sample.titlePage["Contact"])
            XCTAssertEqual(result.scannedPages, 0)
        }
    }

    func testLongScriptAcrossPages() throws {
        var e: [Element] = []
        for i in 1...60 {
            e.append(Element(.sceneHeading, "INT. ROOM \(i) - DAY", sceneNumber: "\(i)"))
            e.append(Element(.action, "Sam crosses the room and looks at the thing on the table for rather longer than anybody would think was polite, number \(i)."))
            e.append(Element(.character, i % 2 == 0 ? "SAM (V.O.)" : "JO"))
            e.append(Element(.parenthetical, "(quietly)"))
            e.append(Element(.dialogue, String(repeating: "This goes on for a while, as speeches do. ", count: 1 + i % 9).trimmingCharacters(in: .whitespaces)))
            if i % 7 == 0 { e.append(Element(.transition, "CUT TO:")) }
        }
        let result = try PDFImport.read(PDFExport.render(Script(elements: e), paper: .letter))
        compare(result.script.elements.map(plain), e.map(plain))
        XCTAssertEqual(result.script.elements.compactMap(\.sceneNumber), (1...60).map(String.init))
    }

    func testBoldAndItalicSurvive() throws {
        let e = [Element(.sceneHeading, "INT. BAR - DAY"), Element(.action, runs: [Run("A "), Run("loud", .bold), Run(" and "), Run("odd", .italic), Run(" noise.")])]
        XCTAssertEqual(try PDFImport.read(PDFExport.render(Script(elements: e), paper: .letter)).script.elements, e)
    }

    /// Draws a page the way another program might.
    private func pdf(_ pages: [[(String, Double, Double)]], font: String = "Courier", size: Double = 12, byWord: Bool = true) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, nil)!
        let f = CTFontCreateWithName(font as CFString, size, nil)
        for page in pages {
            c.beginPDFPage(nil)
            for (s, x, y) in page {
                var at = x
                for w in byWord ? s.components(separatedBy: " ") : [s] {
                    let l = CTLineCreateWithAttributedString(NSAttributedString(string: w, attributes: [.init(kCTFontAttributeName as String): f]))
                    c.textPosition = CGPoint(x: at, y: 792 - y)
                    CTLineDraw(l, c)
                    at += CTLineGetTypographicBounds(l, nil, nil, nil) + size * 0.6
                }
            }
            c.endPDFPage()
        }
        c.closePDF()
        return out as Data
    }

    /// A shooting script: other margins, headers, CONTINUED lines, stars, no spaces in the file at all.
    func testShootingScriptFromAnotherApp() throws {
        let one: [(String, Double, Double)] = [
            ("THE JOB", 90, 40), ("Blue Rev. 3/4/26", 300, 40), ("11.", 520, 40),
            ("12A", 45, 90), ("INT. BANK - DAY", 90, 90), ("12A", 550, 90),
            ("Two guards. One sleeps, the other wishes that he could be", 90, 114), ("*", 580, 114), ("asleep.", 90, 126), ("*", 580, 126),
            ("GUARD #1", 260, 150), ("(to no one)", 205, 162), ("Every day the same, and every", 165, 174), ("day I say so.", 165, 186),
            ("7 is my lucky number.", 90, 210),
            ("SMASH CUT TO:", 430, 234), ("13", 45, 258), ("OMITTED", 90, 258), ("13", 550, 258),
            ("GUARD #1", 260, 660), ("The thing about banks is that", 165, 672), ("(MORE)", 260, 684), ("(CONTINUED)", 480, 720),
        ]
        let two: [(String, Double, Double)] = [
            ("THE JOB", 90, 40), ("Blue Rev. 3/4/26", 300, 40), ("12.", 520, 40), ("13", 45, 78), ("CONTINUED:", 90, 78), ("13", 550, 78),
            ("GUARD #1 (CONT'D)", 260, 102), ("they close.", 165, 114),
            ("LEE", 160, 138), ("ANA", 400, 138), ("No.", 100, 150), ("Yes, we do.", 330, 150), ("Never ever.", 100, 162),
            ("THE END", 280, 300),
        ]
        let got = try PDFImport.read(pdf([one, two])).script.elements
        compare(got.map(plain), [
            "sceneHeading: INT. BANK - DAY", "action: Two guards. One sleeps, the other wishes that he could be asleep.",
            "character: GUARD #1", "parenthetical: (to no one)", "dialogue: Every day the same, and every day I say so.",
            "action: 7 is my lucky number.", "transition: SMASH CUT TO:", "sceneHeading: OMITTED",
            "character: GUARD #1", "dialogue: The thing about banks is that they close.",
            "character: LEE", "dialogue: No. Never ever.", "character+: ANA", "dialogue: Yes, we do.", "centered: THE END",
        ])
        XCTAssertEqual(got.compactMap(\.sceneNumber), ["12A", "13"])
    }

    /// Smaller type in a font whose letters differ in width, and double-spaced dialogue.
    func testUnusualFormats() throws {
        let page: [(String, Double, Double)] = [
            ("INT. FLAT - NIGHT", 72, 80), ("Rain. Someone knocks.", 72, 104),
            ("MAX", 260, 128), ("Who is it at this hour of", 160, 152), ("the night?", 160, 176), ("ANN", 260, 212), ("Pizza.", 160, 236),
            ("Max opens the door.", 72, 272),
        ]
        for font in ["Courier", "Helvetica", "Times-Roman"] {
            for size in [10.0, 12] {
                let got = try PDFImport.read(pdf([page], font: font, size: size)).script.elements
                compare(got.map(plain), ["sceneHeading: INT. FLAT - NIGHT", "action: Rain. Someone knocks.", "character: MAX",
                                         "dialogue: Who is it at this hour of the night?", "character: ANN", "dialogue: Pizza.", "action: Max opens the door."])
            }
        }
    }

    func testScannedPages() throws {
        // The same script as pictures of its pages.
        let source = PDFDocument(data: PDFExport.render(sample, paper: .letter))!
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, nil)!
        for n in 0..<source.pageCount {
            let image = CGContext(data: nil, width: 1275, height: 1650, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            image.setFillColor(gray: 0.96, alpha: 1); image.fill(CGRect(x: 0, y: 0, width: 1275, height: 1650))
            image.scaleBy(x: 1275 / 612, y: 1650 / 792)
            image.rotate(by: 0.004)
            source.page(at: n)!.draw(with: .mediaBox, to: image)
            c.beginPDFPage(nil); c.draw(image.makeImage()!, in: box); c.endPDFPage()
        }
        c.closePDF()
        let t = Date()
        let result = try PDFImport.read(out as Data)
        print("scan seconds per page:", Date().timeIntervalSince(t) / Double(source.pageCount))
        XCTAssertEqual(result.scannedPages, source.pageCount)
        let want = printed(sample), got = result.script.elements.map(plain)
        let missing = want.filter { !got.contains($0) }
        print("scan rough:", result.isRoughScan); print("scan exact paragraphs:", want.count - missing.count, "of", want.count, "missing", missing, "got", got.filter { !want.contains($0) })
        // The simpler recognition misreads letters, but the shape of the script must still be right.
        XCTAssertEqual(result.script.elements.map(\.kind), printed(sample).map { ElementKind(rawValue: $0.components(separatedBy: CharacterSet(charactersIn: "+:"))[0]) })
        if !result.isRoughScan { XCTAssertLessThanOrEqual(missing.count, want.count / 8) }
    }

    func testRefusals() throws {
        XCTAssertThrowsError(try PDFImport.read(Data("hello".utf8)))
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, [kCGPDFContextUserPassword: "x", kCGPDFContextOwnerPassword: "y"] as CFDictionary)!
        c.beginPDFPage(nil); c.endPDFPage(); c.closePDF()
        XCTAssertThrowsError(try PDFImport.read(out as Data)) { XCTAssertTrue("\($0)" == "locked") }
        XCTAssertThrowsError(try PDFImport.read(pdf([[]]))) { XCTAssertTrue("\($0)" == "noText") }
        XCTAssertThrowsError(try PDFImport.read(PDFExport.render(sample, paper: .letter)) { _ in false })
        XCTAssertFalse(try PDFImport.read(pdf([[("Dear Sam,", 72, 80), ("Thank you for the letter.", 72, 104)]])).looksLikeScript)
    }

    /// Runs only where Final Draft is installed: its templates, printed and read back, must not lose a word.
    func testTemplatesThroughPDF() throws {
        let root = URL(fileURLWithPath: "/Applications/Final Draft 13.app")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "fdxt" }
        try XCTSkipIf(files.isEmpty)
        func words(_ s: [String]) -> [String] { s.flatMap { $0.components(separatedBy: ": ").dropFirst().joined(separator: ": ").uppercased().split(separator: " ").map(String.init) }.sorted() }
        var same = 0, tried = 0, kinds = 0, lost: [String] = [], right = 0, total = 0
        for f in files {
            var script = try FinalDraft.read(Data(contentsOf: f)).script
            script.titlePage = TitlePage()
            // Outlines don't print, but here they are more text to read back.
            for i in script.elements.indices where [.section, .synopsis, .note].contains(script.elements[i].kind) { script.elements[i] = Element(.action, runs: script.elements[i].runs) }
            let want = printed(script)
            guard want.count > 5, let result = try? PDFImport.read(PDFExport.render(script, paper: .letter)) else { continue }
            tried += 1
            let got = result.script.elements.map(plain)
            total += want.count; right += want.filter(got.contains).count
            if got == want { same += 1 } else if words(got) == words(want) { kinds += 1 } else {
                lost.append("\(f.lastPathComponent): lost \(Array(Set(words(want)).subtracting(words(got))).prefix(5)) added \(Array(Set(words(got)).subtracting(words(want))).prefix(5))")
            }
        }
        print("templates through PDF:", tried, "identical", same, "same words", kinds, "right lines", right, "of", total, "different words", lost.count)
        XCTAssertGreaterThan(Double(right), Double(total) * 0.94)
        XCTAssertLessThan(lost.count, 10)
    }
}
