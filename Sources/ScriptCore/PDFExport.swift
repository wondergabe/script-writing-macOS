import CoreText
import Foundation

public enum PDFExport {
    public static func render(_ script: Script, paper: Paper) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: paper.width, height: paper.height)
        let info = [
            kCGPDFContextTitle: script.titlePage["Title"],
            kCGPDFContextAuthor: script.titlePage.author,
        ] as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, info) else { return Data() }

        if !script.titlePage.isEmpty {
            context.beginPDFPage(nil)
            drawTitlePage(script.titlePage, in: context, paper: paper)
            context.endPDFPage()
        }
        for (n, page) in Paginator(paper: paper).paginate(script.elements).pages.enumerated() {
            context.beginPDFPage(nil)
            if n > 0 { draw([Run("\(n + 1).")], x: 108, width: 60, align: .right, y: 36, in: context, paper: paper) }
            for (row, line) in page.lines.enumerated() {
                guard let line else { continue }
                let y = Metrics.margin + Double(row) * Metrics.lineHeight
                for s in line.segments {
                    draw(s.runs, x: s.x, width: s.width, align: s.align, y: y, in: context, paper: paper)
                }
                if let number = line.sceneNumber {
                    draw([Run(number)], x: 54, width: 6, align: .left, y: y, in: context, paper: paper)
                    draw([Run(number)], x: 554.4 - 7.2, width: 5, align: .left, y: y, in: context, paper: paper)
                }
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func font(_ style: TextStyle) -> CTFont {
        let bold = style.contains(.bold), italic = style.contains(.italic)
        let name = bold && italic ? "Courier-BoldOblique" : bold ? "Courier-Bold" : italic ? "Courier-Oblique" : "Courier"
        return CTFontCreateWithName(name as CFString, 12, nil)
    }

    /// `y` is the top of the line, measured down from the top of the paper.
    private static func draw(_ runs: [Run], x: Double, width: Int, align: Metrics.Align, y: Double,
                             in context: CGContext, paper: Paper) {
        let string = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font(run.style)]
            if run.style.contains(.underline) {
                attributes[.init(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue
            }
            string.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        let line = CTLineCreateWithAttributedString(string)
        let slack = Double(width) * Metrics.charWidth - CTLineGetTypographicBounds(line, nil, nil, nil)
        let shift = align == .left ? 0 : align == .right ? slack : slack / 2
        context.textPosition = CGPoint(x: x + shift, y: paper.height - y - 9.5)
        CTLineDraw(line, context)
    }

    private static func drawTitlePage(_ page: TitlePage, in context: CGContext, paper: Paper) {
        var y = 252.0
        func block(_ text: String, _ style: TextStyle = [], gap: Double = 24) {
            guard !text.isEmpty else { return }
            for line in wrapped(text, 60) {
                draw([Run(line, style)], x: 108, width: 60, align: .center, y: y, in: context, paper: paper)
                y += 12
            }
            y += gap
        }
        block(page["Title"].uppercased(), .bold, gap: 36)
        block(page["Credit"])
        block(page.author)
        block(page["Source"])

        func corner(_ text: String, x: Double, _ align: Metrics.Align) {
            guard !text.isEmpty else { return }
            let lines = wrapped(text, 30)
            for (n, line) in lines.enumerated() {
                draw([Run(line)], x: x, width: 30, align: align,
                     y: paper.height - Metrics.margin - Double(lines.count - n) * 12, in: context, paper: paper)
            }
        }
        corner(page["Contact"], x: 108, .left)
        corner(page["Draft date"], x: 324, .right)
    }

    private static func wrapped(_ text: String, _ width: Int) -> [String] {
        let units = Array(text.utf16)
        return Paginator.wrap(units, width: width).map {
            String(decoding: units[$0], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
