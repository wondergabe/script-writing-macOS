import Foundation

/// Reads and writes Final Draft's FDX files.
public enum FinalDraft {
    public struct Imported {
        public var script: Script
        /// Things in the file that this app has no place for, in words a person can read.
        public var notImported: [String]
    }

    public enum ImportError: LocalizedError {
        case notFDX
        public var errorDescription: String? { "This doesn’t look like a Final Draft (.fdx) script." }
    }

    private static let kinds: [String: ElementKind] = [
        "Scene Heading": .sceneHeading, "Action": .action, "General": .action, "Character": .character,
        "Parenthetical": .parenthetical, "Dialogue": .dialogue, "Transition": .transition, "Shot": .shot,
        "New Act": .centered, "End of Act": .centered, "Singing": .lyrics, "Lyrics": .lyrics,
        "Summary": .synopsis, "Note": .note,
    ]

    /// "Outline 2 (Sequences)" is a heading in the outline, which never prints.
    private static func outlineDepth(_ type: String) -> Int? {
        guard type.hasPrefix("Outline ") else { return nil }
        return type.dropFirst(8).first?.wholeNumberValue
    }

    // MARK: Reading

    public static func read(_ data: Data) throws -> Imported {
        // Leading line breaks and spaces in dialogue are significant, so keep whitespace.
        guard let xml = try? XMLDocument(data: data, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]),
              let root = xml.rootElement(), root.name == "FinalDraft",
              let content = root.elements(forName: "Content").first else { throw ImportError.notFDX }

        var elements: [Element] = []
        // Outlines, summaries and notes are hidden text unless the writer has made them print.
        let shown = Set(root.elements(forName: "ElementSettings").compactMap { e -> String? in
            guard let type = e.attribute(forName: "Type")?.stringValue, let font = e.elements(forName: "FontSpec").first else { return nil }
            return font.attribute(forName: "Style")?.stringValue?.contains("HiddenText") == true ? nil : type
        })
        for p in content.elements(forName: "Paragraph") { append(p, shown: shown, to: &elements) }

        var script = Script(elements: elements)
        if let page = root.elements(forName: "TitlePage").first?.elements(forName: "Content").first {
            script.titlePage = titlePage(page.elements(forName: "Paragraph"))
        }

        var skipped: [String] = []
        func count(_ path: String, _ one: String, _ many: String) {
            let n = (try? root.nodes(forXPath: path).count) ?? 0
            if n > 0 { skipped.append("\(n) \(n == 1 ? one : many)") }
        }
        count(".//ScriptNote", "script note", "script notes")
        count("./Content//Text[@RevisionID]", "revision mark", "revision marks")
        count("./TagData/Tags/Tag", "production tag", "production tags")
        count(".//Beat", "beat", "beats")
        return Imported(script: script, notImported: skipped)
    }

    private static func runs(_ p: XMLElement) -> [Run] {
        p.elements(forName: "Text").map { t in
            var style: TextStyle = []
            for part in (t.attribute(forName: "Style")?.stringValue ?? "").components(separatedBy: "+") {
                switch part {
                case "Bold": style.insert(.bold)
                case "Italic": style.insert(.italic)
                case "Underline": style.insert(.underline)
                default: break
                }
            }
            return Run((t.stringValue ?? "").replacingOccurrences(of: "\r\n", with: "\n"), style)
        }
    }

    private static func append(_ p: XMLElement, shown: Set<String>, to elements: inout [Element]) {
        if let pair = p.elements(forName: "DualDialogue").first {
            var speeches = 0
            for inner in pair.elements(forName: "Paragraph") {
                append(inner, shown: shown, to: &elements)
                if elements.last?.kind == .character {
                    speeches += 1
                    if speeches == 2 { elements[elements.count - 1].dual = true }
                }
            }
            return
        }
        let type = p.attribute(forName: "Type")?.stringValue ?? "Action"
        let depth = outlineDepth(type)
        var kind = depth != nil ? .section : kinds[type] ?? .action
        if !kind.isPrinted, shown.contains(type) { kind = .action }
        if kind == .action, p.attribute(forName: "Alignment")?.stringValue == "Center" { kind = .centered }
        if p.attribute(forName: "StartsNewPage")?.stringValue == "Yes", !elements.isEmpty {
            elements.append(Element(.pageBreak, ""))
        }
        var e = Element(kind, runs: runs(p), depth: kind == .section ? depth ?? 1 : 1)
        if kind == .section || kind == .synopsis {
            // One line each, because that is all a Fountain file has room for.
            e.runs = [Run(e.text.split(whereSeparator: \.isWhitespace).joined(separator: " "))]
        }
        if kind == .sceneHeading {
            e.sceneNumber = p.attribute(forName: "Number")?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        }
        if kind.isUppercase { e.runs = e.runs.map { Run($0.text.uppercased(), $0.style) } }
        if !e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { elements.append(e) }

        if let summary = p.elements(forName: "SceneProperties").first?.elements(forName: "Summary").first {
            let text = summary.elements(forName: "Paragraph")
                .map { runs($0).map(\.text).joined() }
                .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { elements.append(Element(.synopsis, text)) }
        }
    }

    /// Title pages have no field names in FDX, only positioned lines, so this goes by layout.
    private static func titlePage(_ paragraphs: [XMLElement]) -> TitlePage {
        var page = TitlePage()
        var centered: [String] = [], contact: [String] = []
        for p in paragraphs {
            let text = runs(p).map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if p.attribute(forName: "Alignment")?.stringValue == "Center" { centered.append(text) } else { contact.append(text) }
        }
        if !centered.isEmpty { page["Title"] = centered.removeFirst() }
        if let i = centered.firstIndex(where: { $0.lowercased().hasSuffix("by") }) {
            page["Credit"] = centered.remove(at: i)
            if i < centered.count { page["Author"] = centered.remove(at: i) }
        } else if !centered.isEmpty {
            page["Author"] = centered.removeFirst()
        }
        page["Source"] = centered.joined(separator: "\n")
        page["Contact"] = contact.joined(separator: "\n")
        return page
    }

    // MARK: Writing

    public static func write(_ script: Script) -> Data {
        let root = XMLElement(name: "FinalDraft")
        set(root, ["DocumentType": "Script", "Template": "No", "Version": "5"])
        let content = XMLElement(name: "Content")
        root.addChild(content)

        let list = script.elements
        var i = 0
        var breakBefore = false
        while i < list.count {
            let e = list[i]
            if e.kind == .pageBreak { breakBefore = true; i += 1; continue }
            guard e.kind.isPrinted, !e.text.isEmpty else { i += 1; continue }

            // Two speeches side by side share one wrapping paragraph.
            if e.kind == .character, !e.dual {
                let second = speechEnd(list, i)
                if second < list.count, list[second].kind == .character, list[second].dual {
                    let end = speechEnd(list, second)
                    let wrapper = XMLElement(name: "Paragraph"), pair = XMLElement(name: "DualDialogue")
                    if breakBefore { set(wrapper, ["StartsNewPage": "Yes"]); breakBefore = false }
                    wrapper.addChild(pair)
                    for inner in list[i..<end] where inner.kind.isPrinted { pair.addChild(paragraph(inner)) }
                    content.addChild(wrapper)
                    i = end
                    continue
                }
            }

            let p = paragraph(e)
            if breakBefore { set(p, ["StartsNewPage": "Yes"]); breakBefore = false }
            if e.kind == .sceneHeading {
                let synopsis = list[(i + 1)...].prefix { $0.kind == .synopsis }.map(\.text).joined(separator: " ")
                if !synopsis.isEmpty {
                    let props = XMLElement(name: "SceneProperties"), summary = XMLElement(name: "Summary")
                    summary.addChild(paragraph(type: nil, runs: [Run(synopsis)]))
                    props.addChild(summary)
                    p.addChild(props)
                }
            }
            content.addChild(p)
            i += 1
        }
        if !script.titlePage.isEmpty { root.addChild(titlePage(script.titlePage)) }

        let xml = XMLDocument(rootElement: root)
        xml.version = "1.0"
        xml.characterEncoding = "UTF-8"
        xml.isStandalone = false
        return xml.xmlData(options: [.nodeCompactEmptyElement])
    }

    private static func speechEnd(_ list: [Element], _ start: Int) -> Int {
        var j = start + 1
        while j < list.count, list[j].kind.continuesSpeech || list[j].kind == .note { j += 1 }
        return j
    }

    private static func set(_ e: XMLElement, _ attributes: KeyValuePairs<String, String>) {
        for (k, v) in attributes { e.addAttribute(XMLNode.attribute(withName: k, stringValue: v) as! XMLNode) }
    }

    private static func paragraph(_ e: Element) -> XMLElement {
        let type: String
        switch e.kind {
        case .sceneHeading, .action, .character, .parenthetical, .dialogue, .transition, .shot: type = e.kind.title
        case .centered: type = "General"
        case .lyrics: type = "Dialogue"
        default: type = "Action"
        }
        let p = paragraph(type: type, runs: InlineNotes.strip(e.runs), centered: e.kind == .centered)
        if let n = e.sceneNumber { set(p, ["Number": n]) }
        return p
    }

    private static func paragraph(type: String?, runs: [Run], centered: Bool = false) -> XMLElement {
        let p = XMLElement(name: "Paragraph")
        if centered { set(p, ["Alignment": "Center"]) }
        if let type { set(p, ["Type": type]) }
        for run in runs.isEmpty ? [Run("")] : runs {
            let t = XMLElement(name: "Text", stringValue: run.text)
            var names: [String] = []
            if run.style.contains(.bold) { names.append("Bold") }
            if run.style.contains(.italic) { names.append("Italic") }
            if run.style.contains(.underline) { names.append("Underline") }
            if !names.isEmpty { set(t, ["Style": names.joined(separator: "+")]) }
            p.addChild(t)
        }
        return p
    }

    private static func titlePage(_ page: TitlePage) -> XMLElement {
        let node = XMLElement(name: "TitlePage"), content = XMLElement(name: "Content")
        node.addChild(content)
        var used = 0
        func line(_ s: String, centered: Bool) {
            content.addChild(paragraph(type: "General", runs: [Run(s)], centered: centered))
            used += 1
        }
        for _ in 0..<17 { line("", centered: true) }
        for text in [page["Title"].uppercased(), page["Credit"], page.author, page["Source"]] where !text.isEmpty {
            text.components(separatedBy: "\n").forEach { line($0, centered: true) }
            line("", centered: true)
        }
        let corner = [page["Draft date"], page["Contact"]].filter { !$0.isEmpty }
            .flatMap { $0.components(separatedBy: "\n") }
        while used < 52 - corner.count { line("", centered: false) }
        corner.forEach { line($0, centered: false) }
        return node
    }
}
