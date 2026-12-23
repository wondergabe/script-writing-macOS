import Foundation

/// A stretch of script that starts at a scene heading or a section, and moves as one piece.
public struct OutlineItem: Identifiable, Equatable, Sendable {
    public var id: Int { elements.lowerBound }
    public var isSection: Bool
    public var title: String
    public var synopsis: String
    public var number: Int?
    public var sceneNumber: String?
    public var depth: Int
    public var elements: Range<Int>
    public var page = 1
    public var eighths = 0

    public static func items(_ elements: [Element]) -> [OutlineItem] {
        let starts = elements.indices.filter { elements[$0].kind == .sceneHeading || elements[$0].kind == .section }
        var scene = 0
        return starts.enumerated().map { n, start in
            let e = elements[start]
            let end = n + 1 < starts.count ? starts[n + 1] : elements.count
            let isSection = e.kind == .section
            if !isSection { scene += 1 }
            let synopsis = elements[(start + 1)..<end].prefix { $0.kind == .synopsis }.map(\.text).joined(separator: " ")
            return OutlineItem(isSection: isSection, title: e.text, synopsis: synopsis, number: isSection ? nil : scene,
                               sceneNumber: e.sceneNumber, depth: e.depth, elements: start..<end)
        }
    }
}
