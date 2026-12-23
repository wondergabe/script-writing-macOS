import PDFKit
import XCTest
@testable import ScriptCore

final class FountainTests: XCTestCase {
    func testParsesStandardScript() {
        let s = Fountain.parse("""
        Title: Big Fish
        Author: A. Writer
        Contact:
            1 Road
            Town

        FADE IN:

        # Act One

        INT. KITCHEN - DAY #1A#

        = They argue.

        Sam enters.
        Slowly.

        SAM (O.S.)
        (quietly)
        It's *very* **cold**.

        JO ^
        Yes.

        CUT TO:

        > THE END <

        ===

        [[a note]]

        /* cut
        this */

        .SNIPER SCOPE

        !!CLOSE ON:
        """)
        XCTAssertEqual(s.titlePage["title"], "Big Fish")
        XCTAssertEqual(s.titlePage["Contact"], "1 Road\nTown")
        XCTAssertEqual(s.elements.map(\.kind), [
            .action, .section, .sceneHeading, .synopsis, .action, .character, .parenthetical, .dialogue,
            .character, .dialogue, .transition, .centered, .pageBreak, .note, .omitted, .sceneHeading, .shot,
        ])
        XCTAssertEqual(s.elements[2].sceneNumber, "1A")
        XCTAssertEqual(s.elements[4].text, "Sam enters.\nSlowly.")
        XCTAssertEqual(s.elements[7].runs, [Run("It's "), Run("very", .italic), Run(" "), Run("cold", .bold), Run(".")])
        XCTAssertTrue(s.elements[8].dual)
        XCTAssertEqual(Fountain.parse(Fountain.write(s)), s)
    }

    func testFadeInIsNotATitlePage() {
        XCTAssertEqual(Fountain.parse("FADE IN:\n\nINT. X - DAY").elements.first?.text, "FADE IN:")
    }

    func testAwkwardTextSurvives() {
        let script = Script(elements: [
            Element(.action, "BANG!"), Element(.action, "INT. is short for interior"), Element(.action, "!important"),
            Element(.action, "# not a section"), Element(.action, "@home"), Element(.action, "...and then"),
            Element(.action, ".45 caliber"), Element(.action, "2 * 3 * 4 = snake_case_name \\*"), Element(.action, "path\\"),
            Element(.character, "McAVOY"), Element(.dialogue, "One\n\nTwo"),
            Element(.character, "SAM"), Element(.action, "Sam says nothing."),
            Element(.transition, "FADE OUT."), Element(.sceneHeading, "THE VOID"), Element(.action, "CUT TO:"),
            Element(.character, "ANN"), Element(.note, "check this"), Element(.dialogue, "Hi."),
            Element(.action, "Then [[inline]] text."), Element(.note, "one\n\ntwo"),
        ])
        XCTAssertEqual(Fountain.parse(Fountain.write(script)), script)
    }

    /// Whatever is typed, saving and reopening must not lose or invent words.
    func testRandomEmphasisRoundTrip() {
        var rng = SystemRandomNumberGenerator()
        let words = ["a", "bc", " ", "*", "_", "\\", "d e", ".", " f", "g "]
        for _ in 0..<5000 {
            let runs = (0..<Int.random(in: 1...5, using: &rng)).map { _ in
                Run(words.randomElement(using: &rng)!, TextStyle(rawValue: Int.random(in: 0...7, using: &rng)))
            }
            let written = Fountain.writeInline(runs)
            XCTAssertEqual(Fountain.parseInline(written).map(\.text).joined(), runs.map(\.text).joined(), written)
        }
        let nested = [Run("a", .bold), Run("b", [.bold, .italic]), Run("c", .underline)]
        XCTAssertEqual(Fountain.parseInline(Fountain.writeInline(nested)), nested)
    }
}

final class FinalDraftTests: XCTestCase {
    func testRoundTrip() throws {
        let script = Script(
            titlePage: TitlePage([.init("Title", "BIG FISH"), .init("Credit", "written by"), .init("Author", "A. Writer"), .init("Contact", "me & you")]),
            elements: [
                Element(.sceneHeading, "INT. KITCHEN - DAY", sceneNumber: "3"), Element(.synopsis, "They argue."),
                Element(.action, runs: [Run("Sam "), Run("runs", [.bold, .underline]), Run(" & <hides>.")]),
                Element(.character, "SAM"), Element(.parenthetical, "(low)"), Element(.dialogue, "Hi."),
                Element(.character, "JO", dual: true), Element(.dialogue, "Yo."),
                Element(.pageBreak, ""), Element(.transition, "CUT TO:"), Element(.shot, "CLOSE ON SAM"), Element(.centered, "THE END"),
            ])
        let back = try FinalDraft.read(FinalDraft.write(script))
        XCTAssertEqual(back.script, script)
        XCTAssertEqual(back.notImported, [])
    }

    /// Final Draft's outline lives between the scenes and must not turn into action that prints.
    func testOutlineStaysOffThePage() throws {
        let xml = """
        <FinalDraft DocumentType="Script"><Content>
        <Paragraph Type="Outline 1 (Acts)"><Text>ACT ONE</Text></Paragraph>
        <Paragraph Type="Outline 3"><Text>They meet</Text></Paragraph>
        <Paragraph Type="Summary"><Text>Over\ncoffee.</Text></Paragraph>
        <Paragraph Type="Scene Heading"><Text>int. bar - day</Text></Paragraph>
        </Content></FinalDraft>
        """
        let e = try FinalDraft.read(Data(xml.utf8)).script.elements
        XCTAssertEqual(e, [Element(.section, "ACT ONE"), Element(.section, "They meet", depth: 3), Element(.synopsis, "Over coffee."), Element(.sceneHeading, "INT. BAR - DAY")])
        XCTAssertEqual(Fountain.parseElements(Fountain.write(elements: e)), e)

        func summary(_ style: String) throws -> ElementKind? {
            let settings = "</Content><ElementSettings Type=\"Summary\"><FontSpec Style=\"\(style)\"/></ElementSettings>"
            return try FinalDraft.read(Data(xml.replacingOccurrences(of: "</Content>", with: settings).utf8)).script.elements[2].kind
        }
        XCTAssertEqual(try summary("Italic+HiddenText"), .synopsis)
        XCTAssertEqual(try summary("Italic"), .action, "a writer who shows summaries wants them on the page")
    }

    func testRejectsOtherXML() {
        XCTAssertThrowsError(try FinalDraft.read(Data("<html/>".utf8)))
    }

    /// Runs only where Final Draft is installed: its own templates must open.
    func testReadsInstalledTemplates() throws {
        let root = URL(fileURLWithPath: "/Applications/Final Draft 13.app/Contents/Resources")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "fdxt" || $0.pathExtension == "fdx" }
        try XCTSkipIf(files.isEmpty, "Final Draft is not installed")
        var kinds: Set<ElementKind> = []
        for f in files {
            let script = try FinalDraft.read(Data(contentsOf: f)).script
            kinds.formUnion(script.elements.map(\.kind))
            _ = Paginator().paginate(script.elements)
            let words = script.elements.map(\.text).joined(separator: " ").split { $0.isWhitespace }.count
            let again = Fountain.parse(Fountain.write(script)).elements
            XCTAssertEqual(again.map(\.text).joined(separator: " ").split { $0.isWhitespace }.count, words, f.lastPathComponent)
        }
        print("templates read:", files.count, kinds.map(\.rawValue).sorted())
    }
}

final class LayoutTests: XCTestCase {
    private func wrap(_ s: String, _ w: Int) -> [String] {
        let u = Array(s.utf16)
        return Paginator.wrap(u, width: w).map { String(decoding: u[$0], as: UTF16.self) }
    }

    func testWrap() {
        XCTAssertEqual(wrap("the cat sat", 7), ["the cat ", "sat"])
        XCTAssertEqual(wrap("abcdefghij", 4), ["abcd", "efgh", "ij"])
        XCTAssertEqual(wrap("well-known", 6), ["well-", "known"])
        XCTAssertEqual(wrap("a\nb", 10), ["a\n", "b"])
        XCTAssertEqual(wrap("", 10), [""])
    }

    private func long(_ n: Int) -> String { (0..<n).map { "word\($0)" }.joined(separator: " ") }

    func testPagesNeverOverflowAndKeepRules() {
        var rng = SystemRandomNumberGenerator()
        for paper in Paper.allCases {
            for mode in [Paginator.Mode.print, .editor] {
                for _ in 0..<60 {
                    var e: [Element] = []
                    for _ in 0..<60 {
                        switch Int.random(in: 0..<8, using: &rng) {
                        case 0: e.append(Element(.sceneHeading, "INT. ROOM - DAY"))
                        case 1: e += [Element(.character, "SAM"), Element(.dialogue, long(.random(in: 1...400, using: &rng)))]
                        case 2: e += [Element(.character, "JO"), Element(.parenthetical, "(low)"), Element(.dialogue, long(30))]
                        case 3: e.append(Element(.pageBreak, ""))
                        case 4: e += [Element(.character, "A"), Element(.dialogue, long(9)), Element(.character, "B", dual: true), Element(.dialogue, long(30))]
                        case 5: e.append(Element(.note, long(12)))
                        default: e.append(Element(.action, long(.random(in: 1...700, using: &rng))))
                        }
                    }
                    let result = Paginator(paper: paper, mode: mode).paginate(e)
                    for page in result.pages {
                        XCTAssertLessThanOrEqual(page.lines.count, paper.lines)
                        let printed = page.lines.compactMap { $0 }
                        // Rows of dual dialogue all report the first cue as their element.
                        if let last = printed.last, !last.isGenerated, mode == .print, page.lines.count > paper.lines - 3,
                           !(last.element + 2 < e.count && e[last.element + 2].dual) {
                            XCTAssertFalse([.character, .parenthetical].contains(e[last.element].kind))
                        }
                    }
                    let shown = result.pages.flatMap(\.lines).compactMap { $0 }.filter { !$0.isGenerated }
                        .flatMap(\.segments).map(\.text).joined(separator: " ").split(separator: " ").count
                    let expected = e.filter { mode == .editor || $0.kind.isPrinted }.map(\.text).joined(separator: " ").split(separator: " ").count
                    XCTAssertEqual(shown, expected)
                }
            }
        }
    }

    func testSplitSpeechGetsMoreAndContinued() {
        let pages = Paginator().paginate([Element(.action, long(200)), Element(.character, "SAM"), Element(.dialogue, long(200))]).pages
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].lines.last??.text, "(MORE)")
        XCTAssertEqual(pages[1].lines.first??.text, "SAM (CONT'D)")
    }

    func testPDF() throws {
        let script = Script(titlePage: TitlePage([.init("Title", "Big Fish")]), elements: [
            Element(.sceneHeading, "INT. KITCHEN - DAY", sceneNumber: "1"), Element(.action, "Sam sits. [[secret]]"),
            Element(.note, "hidden"), Element(.pageBreak, ""), Element(.action, "Later."),
        ])
        let pdf = try XCTUnwrap(PDFDocument(data: PDFExport.render(script, paper: .letter)))
        XCTAssertEqual(pdf.pageCount, 3)
        XCTAssertTrue(pdf.string!.contains("BIG FISH"))
        XCTAssertTrue(pdf.string!.contains("Sam sits."))
        XCTAssertFalse(pdf.string!.contains("secret"))
        XCTAssertFalse(pdf.string!.contains("hidden"))
    }
}

final class SmartTypeTests: XCTestCase {
    func testSuggestions() {
        let t = SmartType([Element(.sceneHeading, "INT. KITCHEN - DAY"), Element(.character, "SAM (V.O.)"), Element(.character, "SALLY"), Element(.character, "SAM")])
        XCTAssertEqual(t.suggestions(for: .character, text: "sa").map(\.text), ["SALLY", "SAM", "SA"])
        XCTAssertEqual(t.suggestions(for: .character, text: "SAM"), [])
        XCTAssertEqual(t.suggestions(for: .character, text: "SAM (V").map(\.text), ["SAM (V.O.)"])
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "EXT. KI").map(\.text), ["EXT. KITCHEN - ", "EXT. KI - "])
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. KITCHEN - N").map(\.text), ["INT. KITCHEN - NIGHT"])
        XCTAssertEqual(t.suggestions(for: .action, text: "SA"), [])
    }

    func testPromptsForANewLine() {
        let script = [Element(.character, "ANN"), Element(.sceneHeading, "INT. BAR - DAY"), Element(.character, "SAM"), Element(.dialogue, "Hi."),
                      Element(.character, "JO (O.S.)"), Element(.dialogue, "Yo."), Element(.character, "")]
        let t = SmartType(script, skipping: 6)
        XCTAssertEqual(t.nextSpeakers(script, before: 6), ["SAM", "JO", "ANN"])
        XCTAssertEqual(t.openers(for: .sceneHeading).first?.text, "INT. ")
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. BAR ").first?.text, "INT. BAR - DAY")
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. BAR").first?.text, "INT. BAR - DAY")
    }

    func testIntroducedPeopleAreOffered() {
        let t = SmartType([Element(.sceneHeading, "INT. BOOTH - NIGHT"), Element(.action, "NORA VANCE (60s) threads film. A BANG outside. MR. ALDER, 70, waits.")])
        XCTAssertEqual(Set(t.speakers), ["MR. ALDER", "NORA", "NORA VANCE"])
        XCTAssertLessThan(t.speakers.firstIndex(of: "NORA")!, t.speakers.firstIndex(of: "NORA VANCE")!)
        let later = SmartType([Element(.action, "NORA VANCE (60s) threads film."), Element(.character, "NORA"), Element(.dialogue, "Hm.")])
        XCTAssertEqual(later.speakers, ["NORA"])
        XCTAssertEqual(t.suggestions(for: .character, text: "ALD").first?.text, "MR. ALDER")
        XCTAssertEqual(t.openers(for: .character).first?.detail, "New")
    }

    func testMentionedPersonSpeaksNext() {
        let t = SmartType([Element(.character, "ANN"), Element(.dialogue, "Hi."), Element(.character, "BO"), Element(.dialogue, "Hi."),
                           Element(.sceneHeading, "EXT. YARD - DAY"), Element(.action, "Bo walks in.")])
        XCTAssertEqual(t.speakers, ["BO", "ANN"])
    }

    /// Return must never swap a finished name or place for a longer one.
    func testFinishedWordsAreLeftAlone() {
        let t = SmartType([Element(.sceneHeading, "INT. CABIN BEDROOM - NIGHT"), Element(.character, "JO"), Element(.character, "JOHN"), Element(.character, "SAM & ANN")])
        XCTAssertEqual(t.suggestions(for: .character, text: "JO").map(\.isHint), [true])
        XCTAssertEqual(t.suggestions(for: .character, text: "SAM").first?.text, "SAM")
        XCTAssertEqual(t.suggestions(for: .character, text: "JOH").first?.text, "JOHN")
        XCTAssertTrue(t.suggestions(for: .character, text: "JO ").allSatisfy(\.isHint))
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. CABIN").first?.text, "INT. CABIN - ")
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. CAB").first?.text, "INT. CABIN BEDROOM - ")
    }

    func testPlacesAndTimesFollowTheStory() {
        let t = SmartType([Element(.sceneHeading, "INT. BAR - NIGHT"), Element(.sceneHeading, "EXT. YARD - NIGHT"), Element(.sceneHeading, "INT. BAR - BACK ROOM - NIGHT")])
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "EXT. ").prefix(2).map(\.text), ["EXT. BAR - BACK ROOM - ", "EXT. YARD - "], "stepping outside, then known exteriors")
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. ").map(\.text), ["INT. BAR - BACK ROOM - ", "INT. BAR - ", "INT. YARD - "])
        XCTAssertEqual(t.suggestions(for: .sceneHeading, text: "INT. SHOP - ").first?.text, "INT. SHOP - NIGHT")
        XCTAssertTrue(t.suggestions(for: .sceneHeading, text: "INT. BAR - B").contains { $0.text == "INT. BAR - BACK ROOM - " })
    }

    func testSuggestionsStayFastInALongScript() {
        var long: [Element] = []
        for i in 0..<1500 { long += [Element(.sceneHeading, "INT. ROOM \(i % 60) - DAY"), Element(.action, "SAM (30s) looks at Ann, who is holding a BIG RED BOX by the window."), Element(.character, "SAM")] }
        let start = Date()
        for _ in 0..<5 { _ = SmartType(long, skipping: long.count - 1) }
        XCTAssertLessThan(Date().timeIntervalSince(start) / 5, 0.25)
        print("suggestions, 4500 paragraphs:", Date().timeIntervalSince(start) / 5)
    }

    func testStatistics() {
        let s = ScriptStatistics([Element(.sceneHeading, "INT. A - DAY"), Element(.character, "SAM"), Element(.dialogue, "one two"),
                                  Element(.character, "SAM (O.S.)"), Element(.dialogue, "three")], pages: 1)
        XCTAssertEqual(s.speakers.first?.words, 3)
        XCTAssertEqual(s.speakers.first?.speeches, 2)
        XCTAssertEqual(s.speakers.first?.scenes, 1)
        XCTAssertEqual(s.interior, 1)
    }
}
