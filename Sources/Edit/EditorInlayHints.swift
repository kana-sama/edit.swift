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
        let horizontalInset: CGFloat
        let verticalInset: CGFloat
        let width: CGFloat

        init(_ hint: LSPInlayHint, font: NSFont) {
            line = CTLineCreateWithAttributedString(NSAttributedString(string: hint.label, attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]))
            horizontalInset = font.pointSize / 3
            verticalInset = font.pointSize / 7
            width = CTLineGetTypographicBounds(line, nil, nil, nil) + 2 * horizontalInset
        }
    }

    private struct Placement {
        let gap: NSRect
        let baseline: CGFloat
        let labels: [Label]
    }

    private weak var editor: EditorTextView?
    private(set) var hints: [LSPInlayHint] = []
    private var transientBaseline: [LSPInlayHint]?
    private var editingLines: Set<Int> = []
    private var editedLayout: NSRange?
    private var placements: [Placement] = []
    private var replacingBuffer = false
    var isEmpty: Bool { hints.isEmpty }
#if EDIT_AGENT_CHECKS
    var gapsForCheck: [NSRect] { placements.map(\.gap) }
#endif

    init(editor: EditorTextView) { self.editor = editor }

    func withBufferReplacement(_ replace: () -> Void) {
        replacingBuffer = true
        defer { replacingBuffer = false }
        replace()
    }

    func install(_ updated: [LSPInlayHint], replacingBuffer: Bool = false) {
        if replacingBuffer {
            transientBaseline = nil
            editingLines.removeAll()
            editedLayout = nil
            placements.removeAll()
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
        if hints.isEmpty { placements.removeAll() }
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

    func sourceDidEdit(_ changes: [EditorTextChange], in text: NSString, transient: Bool) {
        guard !replacingBuffer else { return }
        if transient, transientBaseline == nil { transientBaseline = hints }
        guard !changes.isEmpty else {
            hints = []
            editingLines.removeAll()
            return
        }
        // Edits are ordered in source coordinates. A hint at the edit has no reliable anchor.
        let changes = changes.sorted { $0.range.location < $1.range.location }
        if editor?.syntaxLanguage != .plainText {
            recordEditingLines(after: changes, in: text)
        }
        guard !hints.isEmpty else { return }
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

    private func recordEditingLines(after changes: [EditorTextChange], in text: NSString) {
        func line(at offset: Int) -> LineEditing.Line {
            LineEditing.line(at: min(max(0, offset), text.length), in: text)
        }
        editingLines = Set(editingLines.map { start in
            var delta = 0
            for change in changes where change.range.location <= start {
                if change.range.upperBound > start { return line(at: change.range.location + delta).start }
                delta += change.delta
            }
            return line(at: start + delta).start
        })
        var delta = 0
        for change in changes {
            let start = change.range.location + delta
            let end = start + change.range.length + change.delta
            let first = line(at: start)
            let last = line(at: end)
            editingLines.insert(first.start)
            editingLines.insert(last.start)
            if !hints.isEmpty {
                let edited = NSRange(first.start..<last.end)
                editedLayout = editedLayout.map { NSUnionRange($0, edited) } ?? edited
            }
            delta += change.delta
        }
    }

    func refreshEditedLayout() {
        guard let editedLayout else { return }
        self.editedLayout = nil
        editor?.invalidateDisplayParagraphs(in: editedLayout)
    }

    func selectionDidChange() {
        guard !editingLines.isEmpty, let editor, let text = editor.textStorage?.mutableString,
              editor.textLayoutManager?.textContentManager?.hasEditingTransaction != true else { return }
        let current = Set(editor.caretSelections.map {
            LineEditing.line(at: min(text.length, editor.activeEnd(of: $0)), in: text).start
        })
        let finished = editingLines.subtracting(current)
        editingLines.formIntersection(current)
        guard let first = finished.min(), let last = finished.max(), !hints.isEmpty else { return }
        let end = LineEditing.line(at: last, in: text).end
        editor.invalidateDisplayParagraphs(in: NSRange(first..<end), preservingWrappedRow: true)
        editor.refreshTextForeground(redraw: true)
    }

    func restoreAfterTransientEdit() {
        guard let baseline = transientBaseline else { return }
        transientBaseline = nil
        install(baseline)
        selectionDidChange()
    }

    func hasHints(in range: NSRange) -> Bool {
        range.length > 0 && !editingLines.contains(range.location) && !indices(in: range).isEmpty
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

    func layout() {
        placements.removeAll(keepingCapacity: true)
        guard !isEmpty, let editor, let layout = editor.textLayoutManager else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect
        if let viewport = layout.textViewportLayoutController.viewportRange {
            layout.enumerateTextLayoutFragments(from: viewport.location) { fragment in
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                guard frame.minY <= visible.maxY else { return false }
                if fragment.state == .layoutAvailable, frame.maxY >= visible.minY {
                    for line in fragment.textLineFragments where line.characterRange.length > 0 {
                        let row = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                        if row.minY <= visible.maxY && row.maxY >= visible.minY {
                            placeLabels(on: line, row: row, baseline: row.minY + line.glyphOrigin.y - editor.textBaselineOffset)
                        }
                    }
                }
                return true
            }
        }
        if let length = editor.textStorage?.length, !editingLines.contains(length),
           let last = hints.last, last.offset == length,
           let (row, baseline) = editor.laidOutFinalEmptyLineMetrics(),
           row.maxY >= visible.minY, row.minY <= visible.maxY {
            let font = labelFont(in: editor)
            let labels = indices(in: NSRange(location: length, length: 0)).map { Label(hints[$0], font: font) }
            let width = labels.reduce(0) { $0 + $1.width }
            place(labels, row: row, baseline: baseline, start: row.minX, end: row.minX + width)
        }
    }

    private func placeLabels(on line: NSTextLineFragment, row: NSRect, baseline: CGFloat) {
        let text = line.attributedString
        let source = text.string as NSString
        let range = line.characterRange
        if range.location == 0, let labels = text.attribute(Self.leading, at: 0, effectiveRange: nil) as? [Label] {
            let width = labels.reduce(0) { $0 + $1.width }
            place(labels, row: row, baseline: baseline, start: row.minX - width, end: row.minX)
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
            place(labels, row: row, baseline: baseline, start: start, end: min(edge, row.maxX))
        }
    }

    private func place(_ labels: [Label], row: NSRect, baseline: CGFloat, start: CGFloat, end: CGFloat) {
        guard end > start else { return }
        let gap = NSRect(x: start, y: row.minY, width: end - start, height: row.height)
        placements.append(Placement(gap: gap, baseline: baseline, labels: labels))
    }

    func excludingHints(from rect: NSRect) -> [NSRect] {
        guard !placements.isEmpty else { return [rect] }
        var left = rect.minX
        var pieces: [NSRect] = []
        let gaps = placements.map(\.gap).filter { $0.intersects(rect) }.sorted { $0.minX < $1.minX }
        for gap in gaps {
            if gap.minX > left { pieces.append(NSRect(x: left, y: rect.minY, width: gap.minX - left, height: rect.height)) }
            left = max(left, gap.maxX)
        }
        if left < rect.maxX { pieces.append(NSRect(x: left, y: rect.minY, width: rect.maxX - left, height: rect.height)) }
        return pieces
    }

    func caretOutsideHints(_ rect: NSRect) -> NSRect {
        guard let placement = placements.first(where: { $0.gap.contains(NSPoint(x: rect.minX, y: rect.midY)) })
        else { return rect }
        return rect.offsetBy(dx: placement.gap.maxX - rect.minX, dy: 0)
    }

    func draw(in dirtyRect: NSRect, context: CGContext) {
        guard let editor, placements.contains(where: { $0.gap.intersects(dirtyRect) }) else { return }
        let selection = editor.textSegmentRects(for: [editor.selectedRange()], type: .selection, excludingInlays: false)
        for placement in placements where placement.gap.intersects(dirtyRect) {
            // AppKit paints the primary selection through kern gaps, including while inactive.
            for selected in selection {
                let covered = selected.intersection(placement.gap).intersection(dirtyRect)
                if !covered.isEmpty { editor.drawBackgroundBehindInlay(in: covered) }
            }
            paint(placement, context: context)
        }
    }

    private func labelFont(in editor: EditorTextView) -> NSFont {
        let pointSize = editor.font?.pointSize ?? EditorTextView.defaultFont.pointSize
        return MonospaceFont.regular.at(pointSize * 0.75)
    }

    private func paint(_ placement: Placement, context: CGContext) {
        var x = placement.gap.minX
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: placement.gap)
        for label in placement.labels {
            let width = placement.gap.maxX - x
            let availableTextWidth = width - 2 * label.horizontalInset
            guard availableTextWidth > 0 else { break }
            let line = width + 0.01 >= label.width ? label.line
                : CTLineCreateTruncatedLine(label.line, availableTextWidth, .end, nil)
            if let line {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                let backing = NSRect(x: x, y: placement.baseline - ascent,
                                     width: textWidth + 2 * label.horizontalInset, height: ascent + descent)
                    .insetBy(dx: 0, dy: -label.verticalInset)
                NSColor.labelColor.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: backing, xRadius: 4, yRadius: 4).fill()
                context.saveGState()
                context.translateBy(x: x + label.horizontalInset, y: placement.baseline)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity
                context.textPosition = .zero
                context.setFillColor(NSColor.secondaryLabelColor.cgColor)
                CTLineDraw(line, context)
                context.restoreGState()
            }
            x += label.width
        }
    }
}
