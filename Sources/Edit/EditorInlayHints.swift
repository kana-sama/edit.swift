import AppKit
import CoreText

/// Paint beside laid-out source rows. Hints never participate in TextKit measurement or hit testing.
@MainActor
final class EditorInlayHints {
    static let pointerRadiusInLines: CGFloat = 8
    private weak var editor: EditorTextView?
    private(set) var hints: [LSPInlayHint] = []
    private var transientBaseline: [LSPInlayHint]?
    private var carets: [Int] = []
    private var pointerInWindow: NSPoint?
    var isEmpty: Bool { hints.isEmpty }

    init(editor: EditorTextView) { self.editor = editor }

    func install(_ updated: [LSPInlayHint], replacingBuffer: Bool = false) {
        if replacingBuffer {
            transientBaseline = nil
        } else if transientBaseline != nil {
            transientBaseline = updated
            if !updated.isEmpty { return }
        }
        guard hints != updated, let editor else { return }
        let trackingChanged = isEmpty != updated.isEmpty
        hints = updated
        if isEmpty { pointerInWindow = nil }
        if trackingChanged && !editor.hasPointerHovers { editor.updateTrackingAreas() }
        carets = editor.caretSelections.map { editor.activeEnd(of: $0) }
        editor.refreshTextForeground(redraw: true)
    }

    func pointerMoved(to point: NSPoint?) {
        guard !isEmpty, let editor, pointerInWindow?.y != point?.y else { return }
        if let previous = pointerInWindow { editor.invalidateInlayHints(near: previous) }
        pointerInWindow = point
        if let point { editor.invalidateInlayHints(near: point) }
    }

    func selectionDidChange(_ selections: [NSRange]? = nil) {
        guard !isEmpty, let editor else { return }
        let updated = (selections ?? editor.caretSelections).map { editor.activeEnd(of: $0) }
        guard carets != updated else { return }
        carets = updated
        editor.refreshTextForeground(redraw: true)
    }

    func sourceDidEdit(_ changes: [EditorTextChange], transient: Bool) {
        if transient, transientBaseline == nil { transientBaseline = hints }
        guard !hints.isEmpty else { return }
        defer { editor?.refreshTextForeground(redraw: true) }
        guard !changes.isEmpty else { hints = []; return }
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
            // Keep parameter positions usable while waiting for the next server snapshot.
            if let end = hint.parameters.map(\.argument.upperBound).max() {
                for change in changes[index...].prefix(while: { $0.range.location <= hint.offset + end }).reversed() {
                    let start = change.range.location - hint.offset
                    for i in moved.parameters.indices {
                        var range = moved.parameters[i].argument
                        if start + change.range.length <= range.location && start < range.location {
                            range.location += change.delta
                        } else if start <= range.upperBound {
                            guard start >= range.location, start + change.range.length <= range.upperBound else { return nil }
                            range.length += change.delta
                        }
                        moved.parameters[i].argument = range
                    }
                }
            }
            return moved
        }
    }

    func restoreAfterTransientEdit() {
        guard let baseline = transientBaseline else { return }
        transientBaseline = nil
        install(baseline)
        selectionDidChange()
    }

    private struct Row {
        let bounds: NSRect
        let baseline: CGFloat
        let start: CGFloat
        var hints: [LSPInlayHint]
    }

    private struct Placement {
        var frame: NSRect
        let opacity: CGFloat
        let baseline: CGFloat
        var line: CTLine
        let active: [NSRange]
        let label: String
    }

    private func firstHint(at offset: Int) -> Int {
        var start = 0
        var end = hints.count
        while start < end {
            let middle = start + (end - start) / 2
            if hints[middle].offset < offset { start = middle + 1 }
            else { end = middle }
        }
        return start
    }

    private func placements(in dirtyRect: NSRect? = nil) -> [Placement] {
        guard !isEmpty, let editor, let layout = editor.textLayoutManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return [] }
        let visible = editor.charRange(viewport, in: layout)
        let messages = editor.diagnosticMessageFrames(in: visible)
        let sourceFont = editor.font ?? EditorTextView.defaultFont
        let font = MonospaceFont.regular.at(sourceFont.pointSize * 0.9)
        let alignmentLimit = ("000000000000" as NSString).size(withAttributes: [.font: sourceFont]).width
        let pointerY = pointerInWindow.map { editor.convert($0, from: nil).y }
        let caretRows = Set(carets.compactMap { offset in
            visible.location <= offset && offset <= visible.upperBound ? editor.laidOutLineBounds(at: offset)?.minY : nil
        })
        let scroll = editor.enclosingScrollView
        let left = scroll?.visibleContentOrigin.x ?? editor.visibleRect.minX
        let right = scroll.map { $0.contentView.bounds.maxX - $0.contentInsets.right } ?? editor.visibleRect.maxX
        let edge = min(right, editor.visibleRect.maxX) - 8
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        var result: [Placement] = []
        var pending: [Placement] = []

        func opacity(for row: NSRect) -> CGFloat {
            if caretRows.contains(row.minY) { return 1 }
            let minimum: CGFloat = 0.02
            guard let pointerY else { return minimum }
            let distance = max(0, row.minY - pointerY, pointerY - row.maxY)
            let t = max(0, 1 - distance / (Self.pointerRadiusInLines * row.height))
            return minimum + (1 - minimum) * t * t * (3 - 2 * t)
        }

        func place(_ row: Row, alignedAt column: CGFloat) {
            if let dirtyRect, row.bounds.maxY <= dirtyRect.minY || row.bounds.minY >= dirtyRect.maxY { return }
            guard row.start < edge else { return }
            let rowOpacity = opacity(for: row.bounds)
            pending.removeAll(keepingCapacity: true)
            for hint in row.hints {
                let x = pending.last.map { $0.frame.maxX + font.pointSize * 1.2 } ?? 0
                let text = NSMutableAttributedString(string: hint.label, attributes: [
                    .font: font, .foregroundColor: NSColor.secondaryLabelColor,
                ])
                var active: [NSRange] = []
                for caret in carets {
                    let relative = caret - hint.offset
                    guard let match = hint.parameters.last(where: {
                        $0.argument.location <= relative && relative <= $0.argument.upperBound
                    }) else { continue }
                    text.addAttributes([.foregroundColor: NSColor.controlAccentColor,
                                        .font: MonospaceFont.bold.at(font.pointSize)], range: match.name)
                    active.append(match.name)
                }
                let line = CTLineCreateWithAttributedString(text)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                let frame = NSRect(x: x, y: row.bounds.minY, width: width, height: row.bounds.height)
                pending.append(Placement(frame: frame, opacity: rowOpacity, baseline: row.baseline, line: line, active: active, label: hint.label))
            }
            // Give up alignment before truncating any part of this row.
            guard let width = pending.last?.frame.maxX else { return }
            let start = max(left, row.start, min(column, edge - width))
            for var item in pending {
                item.frame.origin.x += start
                let available = edge - item.frame.minX
                if item.frame.width > available {
                    guard available > font.pointSize * 2,
                          let truncated = CTLineCreateTruncatedLine(item.line, available, .end, ellipsis) else { break }
                    item.line = truncated
                    item.frame.size.width = CTLineGetTypographicBounds(truncated, nil, nil, nil)
                }
                result.append(item)
            }
        }

        // Group all visible rows before filtering damage so partial redraws keep their alignment.
        var rows: [Row] = []
        for hint in hints[firstHint(at: visible.location)..<firstHint(at: visible.upperBound)] {
            guard let row = editor.laidOutLineMetrics(at: hint.offset) else { continue }
            if rows.last?.bounds.minY != row.bounds.minY {
                let lens = editor.testCodeLens?.trailingEdge(on: row.bounds) ?? 0
                let message = messages[row.bounds.minY] ?? 0
                let start = max(row.bounds.maxX, lens, message) + 32
                rows.append(Row(bounds: row.bounds, baseline: row.baseline, start: start, hints: []))
            }
            rows[rows.count - 1].hints.append(hint)
        }
        var i = 0
        while i < rows.count {
            var end = i + 1
            var earliest = rows[i].start
            var column = earliest
            // Limit the spread of the whole group, including gradually lengthening lines.
            while end < rows.count, rows[end].bounds.minY <= rows[end - 1].bounds.maxY + 1 {
                let x = rows[end].start
                guard max(column, x) - min(earliest, x) <= alignmentLimit else { break }
                earliest = min(earliest, x)
                column = max(column, x)
                end += 1
            }
            for row in rows[i..<end] { place(row, alignedAt: column) }
            i = end
        }
        return result
    }

#if EDIT_AGENT_CHECKS
    var visibleForCheck: [(frame: NSRect, opacity: CGFloat)] { placements().map { ($0.frame, $0.opacity) } }
    var activeForCheck: [String] {
        placements().flatMap { item in item.active.map { (item.label as NSString).substring(with: $0) } }
    }
#endif

    func draw(in dirtyRect: NSRect, context: CGContext) {
        for item in placements(in: dirtyRect) where item.frame.intersects(dirtyRect) {
            context.saveGState()
            context.setAlpha(item.opacity)
            context.clip(to: item.frame)
            context.translateBy(x: item.frame.minX, y: item.baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(item.line, context)
            context.restoreGState()
        }
    }
}
