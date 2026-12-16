import AppKit

/// Draws the menu bar content as a template image: the system tints it with the menu bar's
/// foreground color (light, dark, highlighted, accessibility contrast) and the circle
/// interiors stay transparent. The drawing handler runs at the screen's backing scale, so
/// the result is sharp on Retina displays.
enum AnswerBarRenderer {
    static let height: CGFloat = 22
    static let circleDiameter: CGFloat = 16
    static let markSpacing: CGFloat = 3
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    static let markFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let pageFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)

    static func image(for display: MenuBarDisplay) -> NSImage? {
        switch display {
        case .hidden:
            return nil
        case .status(let symbol, let text, _):
            return statusImage(symbol: symbol, text: text)
        case .answer(let number, let marks, let page, let pageCount, _):
            return answerImage(number: number, marks: marks, page: page, pageCount: pageCount)
        }
    }

    static func markWidth(_ mark: AnswerMark) -> CGFloat {
        switch mark {
        case .label(let text):
            let width = (text as NSString).size(withAttributes: [.font: markFont]).width
            return max(circleDiameter, ceil(width) + 8)
        case .unresolved, .incomplete, .pending, .failed, .noQuestion:
            return circleDiameter
        }
    }

    /// Batch placeholders are SF Symbols, so they never look like an answer letter.
    private static func symbolName(for mark: AnswerMark) -> String? {
        switch mark {
        case .pending: "hourglass"
        case .failed: "exclamationmark.triangle"
        case .noQuestion: "questionmark.square.dashed"
        case .label, .unresolved, .incomplete: nil
        }
    }

    static func answerImage(number: String, marks: [AnswerMark], page: Int, pageCount: Int) -> NSImage {
        let numberAttributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.black]
        let numberSize = (number as NSString).size(withAttributes: numberAttributes)
        let pageText = pageCount > 1 ? "\(page + 1)/\(pageCount)" : ""
        let pageAttributes: [NSAttributedString.Key: Any] = [.font: pageFont, .foregroundColor: NSColor.black]
        let pageSize = (pageText as NSString).size(withAttributes: pageAttributes)

        let marksWidth = marks.map(markWidth).reduce(0, +) + CGFloat(max(0, marks.count - 1)) * markSpacing
        var width = ceil(numberSize.width) + 4 + marksWidth
        if !pageText.isEmpty { width += 3 + ceil(pageSize.width) }
        width = ceil(width) + 2

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 1
            (number as NSString).draw(at: NSPoint(x: x, y: (height - numberSize.height) / 2), withAttributes: numberAttributes)
            x += ceil(numberSize.width) + 4
            for mark in marks {
                let w = markWidth(mark)
                let rect = NSRect(x: x, y: (height - circleDiameter) / 2, width: w, height: circleDiameter)
                drawMark(mark, in: rect)
                x += w + markSpacing
            }
            if !pageText.isEmpty {
                x += 3 - markSpacing
                (pageText as NSString).draw(at: NSPoint(x: x, y: (height - pageSize.height) / 2 - 1),
                                            withAttributes: pageAttributes)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func drawMark(_ mark: AnswerMark, in rect: NSRect) {
        if let name = symbolName(for: mark) {
            let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { return }
            let size = symbol.size
            symbol.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                   width: size.width, height: size.height))
            return
        }
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.6, dy: 0.6),
                                xRadius: (rect.height - 1.2) / 2, yRadius: (rect.height - 1.2) / 2)
        path.lineWidth = 1.2
        NSColor.black.setStroke()
        let text: String
        switch mark {
        case .label(let label):
            text = label
        case .unresolved:
            path.setLineDash([2, 2], count: 2, phase: 0)
            text = "?"
        case .incomplete:
            path.setLineDash([1, 2], count: 2, phase: 0)
            text = "…"
        case .pending, .failed, .noQuestion:
            return // drawn as symbols above
        }
        path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: markFont, .foregroundColor: NSColor.black]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 + 0.5),
                                withAttributes: attributes)
    }

    static func statusImage(symbol: String, text: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        let symbolSize = symbolImage?.size ?? .zero
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                         .foregroundColor: NSColor.black]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let width = ceil(symbolSize.width + 4 + textSize.width) + 2
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            symbolImage?.draw(in: NSRect(x: 1, y: (height - symbolSize.height) / 2,
                                         width: symbolSize.width, height: symbolSize.height))
            (text as NSString).draw(at: NSPoint(x: 1 + symbolSize.width + 4, y: (height - textSize.height) / 2),
                                    withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        return image
    }
}
