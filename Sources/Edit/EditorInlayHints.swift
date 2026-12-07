import AppKit
import CoreText

/// Reserves horizontal space in display paragraphs while keeping their source offsets.
@MainActor
final class EditorInlayHints {
    private static let leading = NSAttributedString.Key("dev.edit.inlay-hints.leading")
    private static let trailing = NSAttributedString.Key("dev.edit.inlay-hints.trailing")
    private static let separator = CharacterSet.newlines

    private struct Label {
        let line: CTLine
        let left: CGFloat
        let right: CGFloat
        let textWidth: CGFloat
        var width: CGFloat { left + textWidth + right }

        init(_ hint: LSPInlayHint, font: NSFont) {
            line = CTLineCreateWithAttributedString(NSAttributedString(string: hint.label, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]))
            left = hint.paddingLeft ? font.pointSize * 0.55 : 2
            right = hint.paddingRight ? font.pointSize * 0.55 : 2
            textWidth = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
    }

    private weak var editor: EditorTextView?
    private(set) var hints: [LSPInlayHint] = []
    private var transientBaseline: [LSPInlayHint]?
    var isEmpty: Bool { hints.isEmpty }

    init(editor: EditorTextView) { self.editor = editor }

    func install(_ updated: [LSPInlayHint], replacingBuffer: Bool = false) {
        if replacingBuffer {
            transientBaseline = nil
        } else if transientBaseline != nil {
            // The server sees the source before the composition or rename draft.
            transientBaseline = updated
            if !updated.isEmpty { return }
        }
        guard updated != hints, let editor else { return }
        var previous = hints[...]
        var replacement = updated[...]
        while let first = previous.first, first == replacement.first {
            previous.removeFirst()
            replacement.removeFirst()
        }
        while let last = previous.last, last == replacement.last {
            previous.removeLast()
            replacement.removeLast()
        }
        hints = updated
        if !replacingBuffer, let length = editor.textStorage?.length, length > 0,
           let first = [previous.first, replacement.first].compactMap({ $0?.offset }).min(),
           let last = [previous.last, replacement.last].compactMap({ $0?.offset }).max() {
            // The reserved space at an insertion offset can belong to its preceding character.
            let start = min(length - 1, max(0, first - 1))
            let end = min(length, last + 1)
            editor.invalidateDisplayParagraphs(in: NSRange(location: start, length: end - start), preservingWrappedRow: true)
        }
        editor.refreshTextForeground(redraw: true)
    }

    func sourceDidEdit(_ changes: [EditorTextChange], transient: Bool) {
        if transient, transientBaseline == nil { transientBaseline = hints }
        guard !hints.isEmpty else { return }
        guard !changes.isEmpty else {
            hints = []
            return
        }
        // Edits are ordered in source coordinates. A hint at the edit has no reliable anchor.
        let changes = changes.sorted { $0.range.location < $1.range.location }
        var index = 0
        var delta = 0
        hints = hints.compactMap { hint in
            while index < changes.count, changes[index].range.upperBound < hint.offset {
                delta += changes[index].delta
                index += 1
            }
            if index < changes.count, changes[index].range.location <= hint.offset { return nil }
            var moved = hint
            moved.offset += delta
            return moved
        }
    }

    func restoreAfterTransientEdit() {
        guard let baseline = transientBaseline else { return }
        transientBaseline = nil
        install(baseline)
    }

    func hasHints(in range: NSRange) -> Bool {
        range.length > 0 && !indices(in: range).isEmpty
    }

    func reserveSpace(in paragraph: NSMutableAttributedString, range: NSRange) {
        guard let editor else { return }
        let font = labelFont(in: editor)
        let text = paragraph.string as NSString
        let indices = indices(in: range)
        var index = indices.lowerBound
        while index < indices.upperBound {
            let offset = hints[index].offset - range.location
            var labels: [Label] = []
            repeat {
                labels.append(Label(hints[index], font: font))
                index += 1
            } while index < indices.upperBound && hints[index].offset == range.location + offset
            let width = labels.reduce(0) { $0 + $1.width }
            if offset == text.length, let last = Unicode.Scalar(text.character(at: offset - 1)),
               Self.separator.contains(last) { continue }
            if offset == 0 {
                let style = paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle ?? .default
                guard let indented = style.mutableCopy() as? NSMutableParagraphStyle else { continue }
                indented.firstLineHeadIndent += width
                paragraph.addAttribute(.paragraphStyle, value: indented, range: NSRange(location: 0, length: range.length))
                paragraph.addAttribute(Self.leading, value: labels, range: text.rangeOfComposedCharacterSequence(at: 0))
            } else {
                let host = text.rangeOfComposedCharacterSequence(at: offset - 1)
                // A UTF-16 position within a grapheme cannot separate its shaped glyphs.
                guard host.upperBound == offset else { continue }
                paragraph.addAttributes([.kern: width, Self.trailing: labels], range: host)
            }
        }
    }

    private func indices(in range: NSRange) -> Range<Int> {
        func lowerBound(_ offset: Int) -> Int {
            var start = 0
            var end = hints.count
            while start < end {
                let middle = start + (end - start) / 2
                if hints[middle].offset < offset { start = middle + 1 }
                else { end = middle }
            }
            return start
        }
        let end = range.upperBound == editor?.textStorage?.length ? range.upperBound + 1 : range.upperBound
        return lowerBound(range.location)..<lowerBound(end)
    }

    func draw(in dirtyRect: NSRect, context: CGContext) {
        guard !isEmpty, let editor, let layout = editor.textLayoutManager else { return }
        let origin = editor.textContainerOrigin
        if let viewport = layout.textViewportLayoutController.viewportRange {
            layout.enumerateTextLayoutFragments(from: viewport.location) { fragment in
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                guard frame.minY <= dirtyRect.maxY else { return false }
                if fragment.state == .layoutAvailable, frame.maxY >= dirtyRect.minY {
                    for line in fragment.textLineFragments where line.characterRange.length > 0 {
                        let row = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                        if row.minY <= dirtyRect.maxY && row.maxY >= dirtyRect.minY {
                            draw(line, row: row, baseline: row.minY + line.glyphOrigin.y - editor.textBaselineOffset,
                                 context: context)
                        }
                    }
                }
                return true
            }
        }
        if let length = editor.textStorage?.length, let last = hints.last, last.offset == length,
           let (row, baseline) = editor.laidOutFinalEmptyLineMetrics(),
           row.maxY >= dirtyRect.minY, row.minY <= dirtyRect.maxY {
            let font = labelFont(in: editor)
            let labels = indices(in: NSRange(location: length, length: 0)).map { Label(hints[$0], font: font) }
            paint(labels, at: row.minX, baseline: baseline, limit: dirtyRect.maxX, context: context)
        }
    }

    private func draw(_ line: NSTextLineFragment, row: NSRect, baseline: CGFloat, context: CGContext) {
        let text = line.attributedString
        let source = text.string as NSString
        let range = line.characterRange
        if range.location == 0, let labels = text.attribute(Self.leading, at: 0, effectiveRange: nil) as? [Label] {
            let width = labels.reduce(0) { $0 + $1.width }
            paint(labels, at: row.minX - width, baseline: baseline, limit: row.minX, context: context)
        }
        text.enumerateAttribute(Self.trailing, in: range) { value, host, _ in
            guard let labels = value as? [Label] else { return }
            let width = labels.reduce(0) { $0 + $1.width }
            let end = host.upperBound
            let remaining = NSRange(location: end, length: range.upperBound - end)
            let atRowEnd = remaining.length == 0 ||
                source.rangeOfCharacter(from: Self.separator.inverted, options: [], range: remaining).location == NSNotFound
            // TextKit places the insertion position halfway across additional kerning.
            // At the row boundary the occupied width is available in the typographic bounds.
            // Tab stops consume the extra kern. In that case use the native tab's available space.
            let adjustment = source.character(at: host.location) == 9 ? 0 : width / 2
            let edge = atRowEnd ? row.maxX : row.minX + line.locationForCharacter(at: end).x + adjustment
            let start = max(edge - width, row.minX + line.locationForCharacter(at: host.location).x)
            paint(labels, at: start, baseline: baseline, limit: min(edge, row.maxX), context: context)
        }
    }

    private func labelFont(in editor: EditorTextView) -> NSFont {
        let pointSize = editor.font?.pointSize ?? EditorTextView.defaultFont.pointSize
        return MonospaceFont.regular.at(pointSize * 0.85)
    }

    private func paint(_ labels: [Label], at start: CGFloat, baseline: CGFloat, limit: CGFloat, context: CGContext) {
        var x = start
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.setFillColor(NSColor.secondaryLabelColor.cgColor)
        for label in labels {
            let width = limit - x - label.left - label.right
            guard width > 0 else { break }
            context.textPosition = CGPoint(x: x + label.left, y: 0)
            let line = width >= label.textWidth ? label.line : CTLineCreateTruncatedLine(label.line, width, .end, nil)
            if let line { CTLineDraw(line, context) }
            x += label.width
        }
    }
}
