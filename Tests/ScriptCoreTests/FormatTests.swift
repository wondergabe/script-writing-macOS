import XCTest
@testable import ScriptCore

final class FormatTests: XCTestCase {
    private func titles(_ e: [Element]) -> [String] { FormatCheck.issues(e).map(\.title) }

    func testStandardScriptHasNothingToCheck() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/Sample.fountain")
        let script = Fountain.parse(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(titles(script.elements), [])
        XCTAssertEqual(Loose.tidy(script.elements), script.elements)
    }

    func testFindsWhatIsWrong() {
        XCTAssertEqual(FormatCheck.issues([Element(.sceneHeading, "INT KITCHEN—NIGHT")])[0].fix, [Element(.sceneHeading, "INT. KITCHEN - NIGHT")])
        XCTAssertEqual(titles([Element(.sceneHeading, "INT. DRIVE-IN")]), [])
        XCTAssertEqual(titles([Element(.dialogue, "Hello.")]), ["Dialogue with no character above it"])
        XCTAssertEqual(titles([Element(.character, "SAM"), Element(.note, "x"), Element(.dialogue, "Hello.")]), [])
        XCTAssertEqual(titles([Element(.character, "SAM"), Element(.action, "He goes.")]), ["Character with nothing to say"])
        XCTAssertEqual(titles([Element(.action, "A clock: 10:30."), Element(.action, "He says: no.")]), [])
    }

    private static let H = Element(.sceneHeading, "INT. BAR - DAY"), A = Element(.action, "Sam waits by the door."), C = Element(.character, "SAM"), D = Element(.dialogue, "Hello.")

    /// A script long enough to have habits: scenes with a time, numbered or not, and full sentences.
    private func habits(numbered: Bool = false) -> [Element] {
        (0..<12).flatMap { n -> [Element] in
            [Element(.sceneHeading, "INT. BAR - DAY", sceneNumber: numbered ? "\(n + 1)" : nil), Element(.action, "SAM and JO wait by the long bar."), Self.C, Self.D,
             Element(.character, "JO"), Element(.dialogue, "Is anyone else coming tonight?")]
        }
    }

    /// Each check catches its mistake, and its fix leaves nothing more of the kind to find.
    func testEveryCheck() {
        let (H, A, C, D) = (Self.H, Self.A, Self.C, Self.D), h = habits()
        func E(_ k: ElementKind, _ t: String) -> Element { Element(k, t) }
        let numbered = habits(numbered: true)
        var twice = numbered
        twice[6].sceneNumber = "1"
        let resumed = (0..<4).flatMap { _ in [H, A, C, D, A, E(.character, "SAM (CONT'D)"), D] }
        let cases: [(FormatRule, [Element], [Element]?)] = [
            (.headingAsAction, [E(.action, "int. bar - day"), A], [H, A]),
            (.headingAsAction, [H, A, C, D, E(.dialogue, "INT. BAR - DAY"), A], [H, A, C, D, H, A]),
            (.dialogueAsAction, [H, A, C, D, E(.action, "Sam: Hello.")], nil),
            (.characterAsAction, [H, A, C, D, A, E(.action, "SAM"), D], [H, A, C, D, A, C, D]),
            (.asideAsAction, [H, A, C, E(.action, "(low)"), D], [H, A, C, E(.parenthetical, "(low)"), D]),
            (.transitionAsAction, [H, A, E(.action, "Cut to:"), H, A], [H, A, E(.transition, "CUT TO:"), H, A]),
            (.capitals, [E(.sceneHeading, "Int. Bar - Day"), A], [H, A]),
            (.capitals, [H, A, E(.character, "Sam (O.S.)"), D], [H, A, E(.character, "SAM (O.S.)"), D]),
            (.capitals, [H, A, E(.transition, "Cut to:"), H, A], [H, A, E(.transition, "CUT TO:"), H, A]),
            (.headingPunctuation, [E(.sceneHeading, "INT BAR-DAY."), A], [H, A]),
            (.headingPunctuation, [E(.sceneHeading, "INT.BAR, DAY"), A], [H, A]),
            (.headingPunctuation, [E(.sceneHeading, "EXT/INT CAR - DAY"), A], [E(.sceneHeading, "INT./EXT. CAR - DAY"), A]),
            (.headingIntro, h + [E(.sceneHeading, "THE WOODS - DAY"), A], nil),
            (.headingPlace, [E(.sceneHeading, "INT. - DAY"), A], nil),
            (.headingTime, h + [E(.sceneHeading, "INT. BAR"), A], nil),
            (.emptyScene, [H, H, A], nil),
            (.sceneNumber, twice, nil),
            (.sceneNumber, numbered + [H, A], nil),
            (.cuePunctuation, [H, A, E(.character, "SAM(vo)"), D], [H, A, E(.character, "SAM (V.O.)"), D]),
            (.cuePunctuation, [H, A, E(.character, "SAM:"), D], [H, A, C, D]),
            (.cuePunctuation, [H, A, E(.character, "SAM (CONTD"), D], [H, A, E(.character, "SAM (CONT'D)"), D]),
            (.silentCharacter, [H, A, C, A], nil),
            (.orphanDialogue, [H, D], nil),
            (.dualDialogue, [H, A, Element(.character, "SAM", dual: true), D], [H, A, C, D]),
            (.parentheses, [H, A, C, E(.parenthetical, "((low.)"), D], [H, A, C, E(.parenthetical, "(low)"), D]),
            (.asideInDialogue, [H, A, C, E(.dialogue, "(low) Hello.")], [H, A, C, E(.parenthetical, "(low)"), D]),
            (.extensionAsAside, [H, A, C, E(.parenthetical, "(V.O.)"), D], [H, A, E(.character, "SAM (V.O.)"), D]),
            (.transitionPunctuation, [H, A, E(.transition, "CUT TO"), H, A], [H, A, E(.transition, "CUT TO:"), H, A]),
            (.transitionPunctuation, [H, A, E(.transition, "FADE OUT:")], [H, A, E(.transition, "FADE OUT.")]),
            (.transitionAtStart, [E(.transition, "FADE IN:"), H, A], [E(.action, "FADE IN:"), H, A]),
            (.emptyLine, [H, E(.action, ""), A], [H, A]),
            (.spacing, [H, E(.action, "   Sam waits  by the door.")], [H, A]),
            (.openNote, [H, E(.action, "Sam waits. [[why")], nil),
            (.pageBreak, [H, A, E(.pageBreak, "")], [H, A]),
            (.characterName, h + [E(.character, "S.A.M."), D], nil),
            (.placeName, h.map { $0 == H ? E(.sceneHeading, "INT. KITCHEN - DAY") : $0 } + [E(.sceneHeading, "INT. KITCHN - DAY"), A], nil),
            (.sameSpeaker, [H, A, C, D, C, D], nil),
            (.continued, resumed + [H, A, C, D, A, C, D], nil),
            (.introduction, [H, A, C, D], nil),
            (.longName, [H, A, E(.character, "SAM WALKS ALL THE WAY ACROSS THE ROOM TO THE DOOR"), D], nil),
            (.trailingAside, [H, A, C, D, E(.parenthetical, "(leaves)"), A], nil),
            (.longAside, [H, A, C, E(.parenthetical, "(" + String(repeating: "walks and ", count: 12) + ")"), D], nil),
            (.asideStyle, [H, A, C, E(.parenthetical, "(Quietly)"), D], [H, A, C, E(.parenthetical, "(quietly)"), D]),
            (.sceneOpening, [H, C, D], nil),
            (.transitionPlace, [H, A, E(.transition, "CUT TO:"), A], nil),
            (.longAction, [H, E(.action, String(repeating: "Sam waits by the door. ", count: 25))], nil),
            (.endPunctuation, h + [E(.action, "Sam gets up and walks out")], nil),
            (.sentenceStart, h + [E(.action, "sam gets up and walks out.")], nil),
        ]
        XCTAssertEqual(Set(FormatRule.allCases).subtracting(cases.map(\.0)), [], "checks with no example")
        for (rule, script, wanted) in cases {
            let found = FormatCheck.issues(script).filter { $0.rule == rule }
            XCTAssertEqual(found.count, script == twice ? 2 : 1, "\(rule)")
            XCTAssertFalse(FormatCheck.issues(script, without: [rule]).contains { $0.rule == rule }, "\(rule) can be turned off")
            if let wanted { XCTAssertEqual(FormatCheck.fixed(script).elements, wanted, "\(rule)") }
            if let issue = found.first, let fix = issue.fix {
                var after = script
                after.replaceSubrange(issue.elements, with: fix)
                XCTAssertLessThan(FormatCheck.issues(after).filter { $0.rule == rule }.count, found.count, "\(rule) is still there after its fix")
            }
        }
        XCTAssertEqual(FormatCheck.issues(h), [])
        XCTAssertEqual(FormatCheck.issues(numbered), [])
        XCTAssertEqual(FormatCheck.issues(resumed).map(\.rule), [.introduction])
    }

    /// Unusual but correct.
    func testLeavesGoodWritingAlone() {
        let good = habits() + [
            Element(.sceneHeading, "INT./EXT. CAR (MOVING) - LATE AFTERNOON"), Element(.action, "BANG!"), Element(.action, "Dust.  Then nothing at all, for a while..."),
            Element(.character, "McCLANE (INTO PHONE)"), Element(.dialogue, "iPhone? ...no. [[check this]]"), Element(.character, "COP #1"), Element(.dialogue, "Fine."),
            Element(.character, "COP #2"), Element(.parenthetical, "(to Jo, re: the V.O.)"), Element(.dialogue, "Fine, he said (twice)."),
            Element(.shot, "CLOSE ON THE DOOR"), Element(.action, "It's 10:30. The sign reads: KEEP OUT."), Element(.transition, "FADE OUT."),
        ]
        XCTAssertEqual(FormatCheck.issues(good).map { "\($0.rule): \($0.excerpt)" }, [])
    }

    func testNameSlips() {
        let nora = (0..<3).flatMap { _ in [Element(.character, "NORA"), Element(.dialogue, "Hi."), Element(.character, "THEO"), Element(.dialogue, "Hi.")] }
        let found = FormatCheck.issues(nora + [Element(.character, "NROA (O.S.)"), Element(.dialogue, "Hi.")])
        XCTAssertEqual(found.map(\.fix), [[Element(.character, "NORA (O.S.)")]])
        XCTAssertFalse(found[0].isCertain)
        XCTAssertFalse(FormatCheck.isSlip("COP 1", for: "COP 2"))
        XCTAssertFalse(FormatCheck.isSlip("NORA", for: "THEO"))
    }

    /// Reports what the check says about scripts on this Mac. Runs only when asked.
    func testReport() throws {
        guard let paths = ProcessInfo.processInfo.environment["COLDOPEN_CHECK"] else { return }
        for path in paths.split(separator: ":").map(String.init) {
            let e = try FinalDraft.read(Data(contentsOf: URL(fileURLWithPath: path))).script.elements
            let t = Date(), issues = FormatCheck.issues(e), ms = Int(Date().timeIntervalSince(t) * 1000)
            print("CHECK ==== \((path as NSString).lastPathComponent): \(e.count) paragraphs, \(issues.filter { !$0.isSuggestion }.count) mistakes, \(issues.filter(\.isSuggestion).count) suggestions, \(ms) ms")
            for (rule, list) in Dictionary(grouping: issues, by: \.rule).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                print("CHECK \(rule.isSuggestion ? "s" : "M") \(rule.rawValue) \(list.count)")
                for i in list.prefix(40) { print("CHECK      \(i.excerpt.prefix(75).replacingOccurrences(of: "\n", with: "/")) -> \(i.fix?.map(\.text).joined(separator: " | ").prefix(60).replacingOccurrences(of: "\n", with: "/") ?? "-")") }
            }
        }
    }
}
