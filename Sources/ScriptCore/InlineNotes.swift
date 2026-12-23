import Foundation

/// Notes and omitted text written inside a line, like "He sits. [[why here?]]", stay off the printed page.
public enum InlineNotes {
    private static let pattern = try! NSRegularExpression(
        pattern: #" ?\[\[.*?\]\]| ?/\*.*?\*/"#, options: .dotMatchesLineSeparators)

    public static func strip(_ runs: [Run]) -> [Run] {
        let text = runs.map(\.text).joined()
        guard text.contains("[[") || text.contains("/*") else { return runs }
        let ns = text as NSString
        let holes = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        guard !holes.isEmpty else { return runs }
        var out: [Run] = []
        var position = 0
        for run in runs {
            let length = (run.text as NSString).length
            var kept = "", at = position
            for hole in holes where NSMaxRange(hole) > position && hole.location < position + length {
                if hole.location > at { kept += ns.substring(with: NSRange(location: at, length: hole.location - at)) }
                at = max(at, min(NSMaxRange(hole), position + length))
            }
            if at < position + length { kept += ns.substring(with: NSRange(location: at, length: position + length - at)) }
            out.append(Run(kept, run.style))
            position += length
        }
        return Run.merged(out)
    }
}
