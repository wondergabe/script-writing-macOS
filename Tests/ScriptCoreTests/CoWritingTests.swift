import XCTest
@testable import ScriptCore

final class CoWritingTests: XCTestCase {
    private var rng = SystemRandomNumberGenerator()
    private func r(_ range: Range<Int>) -> Int { Int.random(in: range, using: &rng) }

    private func randomDoc() -> LinearDoc {
        LinearDoc((0..<r(1..<6)).map { _ in
            Element(ElementKind.allCases[r(0..<8)], runs: (0..<r(0..<4)).map { _ in
                Run(["ab", "x 😀", "hello", "a\nb"][r(0..<4)], TextStyle(rawValue: r(0..<8)))
            })
        })
    }

    /// Any edit a person could make, found by comparing before and after.
    private func randomChange(_ doc: LinearDoc) -> LinearDoc {
        var e = doc.elements
        let i = r(0..<e.count)
        switch r(0..<7) {
        case 0: e.insert(Element(.dialogue, "new"), at: r(0..<(e.count + 1)))
        case 1: if e.count > 1 { e.remove(at: i) }
        case 2: e[i].kind = ElementKind.allCases[r(0..<8)]
        case 3: e[i].runs = Run.merged(e[i].runs.map { Run($0.text, TextStyle(rawValue: r(0..<8))) })
        case 4: if e.count > 1 { let x = e.remove(at: i); e.insert(x, at: r(0..<(e.count + 1))) }
        case 5: if i + 1 < e.count { e[i].runs = Run.merged(e[i].runs + e[i + 1].runs); e.remove(at: i + 1) }
        default:
            var c = Array(e[i].text)
            c.insert(contentsOf: ["q", "zz", "😁"][r(0..<3)], at: r(0..<(c.count + 1)))
            if c.count > 2, r(0..<2) == 0 { c.remove(at: r(0..<c.count)) }
            e[i].runs = Run.merged([Run(String(c))])
        }
        return LinearDoc(e)
    }

    func testEditsCombineAndReverse() {
        for _ in 0..<4000 {
            let base = randomDoc()
            let x = randomChange(base), y = randomChange(base)
            let a = Delta.between(base, x), b = Delta.between(base, y)
            XCTAssertTrue(a.fits(base))
            XCTAssertEqual(a.applied(to: base), x)
            XCTAssertEqual(a.inverted(base).applied(to: x), base)
            let left = b.transformed(over: a, wins: false).applied(to: x)
            let right = a.transformed(over: b, wins: true).applied(to: y)
            XCTAssertEqual(left, right)
            XCTAssertTrue(left.isSound)
            let z = randomChange(x), c = Delta.between(x, z)
            XCTAssertEqual(a.followed(by: c).applied(to: base), z)
        }
    }

    func testBothPeoplesWordsSurvive() {
        let base = LinearDoc([Element(.action, "Sam walks in.")])
        let a = Delta.between(base, LinearDoc([Element(.action, "Sam slowly walks in.")]))
        let b = Delta.between(base, LinearDoc([Element(.action, "Sam walks in and sits."), Element(.character, "JO")]))
        XCTAssertEqual(b.transformed(over: a, wins: false).applied(to: a.applied(to: base)).elements,
                       [Element(.action, "Sam slowly walks in and sits."), Element(.character, "JO")])
    }

    func testNonsenseIsRefused() {
        let doc = LinearDoc([Element(.action, "abc")])
        func delta(_ steps: [Delta.Step]) -> Delta { var d = Delta(); steps.forEach { d.add($0) }; return d }
        XCTAssertFalse(delta([.keep(9, style: nil, line: nil)]).fits(doc))
        XCTAssertFalse(delta([.drop(4)]).fits(doc))
        XCTAssertFalse(delta([.keep(4, style: nil, line: nil), .text("x", style: 0)]).fits(doc))
        XCTAssertFalse(delta([.text("a\nb", style: 0)]).fits(doc))
        XCTAssertFalse(delta([.keep(1, style: nil, line: LineMeta(.note))]).fits(doc))
        XCTAssertNil(EditHistory().rebase(Delta(), from: 3))
    }

    private struct Guest {
        var doc: LinearDoc
        var queue = GuestQueue(revision: 0)
        var undo = SharedUndo()
        var inbox: [SharedEdit] = []
        var outbox: [(Int, UUID, Delta)] = []
        mutating func send() { if let s = queue.sent { outbox.append((queue.revision, s.id, s.delta)) } }
    }

    /// Several people write, undo, lag and drop offline. Everyone must end up with the same script.
    func testEveryoneConverges() {
        for _ in 0..<250 {
            var host = randomDoc(), history = EditHistory()
            var guests = (0..<3).map { _ in Guest(doc: host) }

            func deliver(_ g: Int) {
                guard !guests[g].outbox.isEmpty else { return }
                let (revision, id, delta) = guests[g].outbox.removeFirst()
                guard !history.edits.contains(where: { $0.id == id }) else { return } // sent twice after a dropout
                let d = history.rebase(delta, from: revision)!
                XCTAssertTrue(d.fits(host))
                host = d.applied(to: host)
                publish(SharedEdit(author: g, id: id, delta: d))
            }
            func publish(_ e: SharedEdit) {
                history.append(e)
                for i in guests.indices { guests[i].inbox.append(e) }
            }
            func read(_ g: Int) {
                guard !guests[g].inbox.isEmpty else { return }
                let e = guests[g].inbox.removeFirst()
                let before = guests[g].queue.sent?.id
                if let d = guests[g].queue.receive(e) {
                    guests[g].doc = d.applied(to: guests[g].doc)
                    guests[g].undo.others(d)
                } else if before == e.id { guests[g].send() }
            }
            func local(_ g: Int, _ d: Delta) {
                guests[g].doc = d.applied(to: guests[g].doc)
                if guests[g].queue.add(d) { guests[g].send() }
            }

            for _ in 0..<40 {
                let g = r(0..<3)
                switch r(0..<9) {
                case 0, 1, 2:
                    let d = Delta.between(guests[g].doc, randomChange(guests[g].doc))
                    if !d.isNothing { guests[g].undo.record(d.inverted(guests[g].doc), joins: r(0..<2) == 0); local(g, d) }
                case 3: if let d = guests[g].undo.undo(guests[g].doc) { local(g, d) }
                case 4: if let d = guests[g].undo.redo(guests[g].doc) { local(g, d) }
                case 5:
                    let d = Delta.between(host, randomChange(host))
                    host = d.applied(to: host)
                    publish(SharedEdit(author: 9, id: UUID(), delta: d))
                case 6: deliver(g)
                case 7: read(g)
                default: // connection lost: whatever was on its way is gone, then everything is caught up
                    if r(0..<2) == 0 { deliver(g) }
                    guests[g].outbox = []
                    guests[g].inbox = Array(history.edits[guests[g].queue.revision...])
                    while !guests[g].inbox.isEmpty { read(g) }
                    guests[g].outbox = []
                    guests[g].send()
                }
            }
            while guests.contains(where: { !$0.inbox.isEmpty || !$0.outbox.isEmpty }) {
                for g in guests.indices { deliver(g); read(g) }
            }
            for g in guests {
                XCTAssertNil(g.queue.sent)
                XCTAssertEqual(g.doc, host)
            }
            XCTAssertTrue(host.isSound)
        }
    }

    func testUndoTakesBackOnlyYourOwn() {
        var doc = LinearDoc([Element(.action, "One.")]), undo = SharedUndo()
        let mine = LinearDoc([Element(.action, "One. Mine.")])
        undo.record(Delta.between(doc, mine).inverted(doc), joins: false)
        doc = mine
        let theirs = Delta.between(doc, LinearDoc([Element(.action, "Theirs. One. Mine.")]))
        doc = theirs.applied(to: doc)
        undo.others(theirs)
        doc = undo.undo(doc)!.applied(to: doc)
        XCTAssertEqual(doc.elements.map(\.text), ["Theirs. One."])
        doc = undo.redo(doc)!.applied(to: doc)
        XCTAssertEqual(doc.elements.map(\.text), ["Theirs. One. Mine."])
    }
}
