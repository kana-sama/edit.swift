import AppKit
import CoreText

/// Paint beside laid-out source rows. Hints never participate in TextKit measurement or hit testing.
@MainActor
final class EditorInlayHints {
    private static let showsBackground = Bundle.main.object(forInfoDictionaryKey: "EditInlayHintBackground") as? Bool ?? true
    private weak var editor: EditorTextView?
    private(set) var hints: [LSPInlayHint] = []
    private var transientBaseline: [LSPInlayHint]?
    private var carets: [Int] = []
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
        hints = updated
        carets = editor.caretSelections.map { editor.activeEnd(of: $0) }
        editor.refreshTextForeground(redraw: true)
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
        let frame: NSRect
        let baseline: CGFloat
        let line: CTLine
        let inset: CGFloat
        let verticalInset: CGFloat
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

    private func rows(in editor: EditorTextView) -> [Row] {
        guard !isEmpty, let layout = editor.textLayoutManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return [] }
        let visible = editor.charRange(viewport, in: layout)
        let messages = editor.diagnosticMessageFrames(in: visible)
        var rows: [Row] = []
        for hint in hints[firstHint(at: visible.location)..<firstHint(at: visible.upperBound)] {
            guard let row = editor.laidOutLineMetrics(at: hint.offset) else { continue }
            if rows.last?.bounds.minY != row.bounds.minY {
                let lens = editor.testCodeLens?.trailingEdge(on: row.bounds) ?? 0
                let message = messages[row.bounds.minY] ?? 0
                let start = max(row.bounds.maxX, lens, message) + 16
                rows.append(Row(bounds: row.bounds, baseline: row.baseline, start: start, hints: []))
            }
            rows[rows.count - 1].hints.append(hint)
        }
        return rows
    }

    private func placements() -> [Placement] {
        guard let editor, !isEmpty else { return [] }
        let rows = rows(in: editor)
        let sourceFont = editor.font ?? EditorTextView.defaultFont
        let font = MonospaceFont.regular.at(sourceFont.pointSize * 0.75)
        let limit = ("000000000000" as NSString).size(withAttributes: [.font: sourceFont]).width
        let edge = editor.visibleRect.maxX - 8
        let inset = font.pointSize / 3
        let margin = font.pointSize * 0.28
        var result: [Placement] = []
        var i = 0
        while i < rows.count {
            var end = i + 1
            var left = rows[i].start
            var right = left
            // Bound the spread of the whole group, including gradually lengthening lines.
            while end < rows.count, rows[end].bounds.minY <= rows[end - 1].bounds.maxY + 1 {
                let x = rows[end].start
                guard max(right, x) - min(left, x) <= limit else { break }
                left = min(left, x)
                right = max(right, x)
                end += 1
            }
            for row in rows[i..<end] {
                var x = right
                for hint in row.hints {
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
                    var line = CTLineCreateWithAttributedString(text)
                    var width = CTLineGetTypographicBounds(line, nil, nil, nil)
                    if x == right && x + width + 2 * inset > edge { x = row.start }
                    let available = edge - x - 2 * inset
                    if width > available {
                        guard available > font.pointSize * 2,
                              let truncated = CTLineCreateTruncatedLine(line, available, .end, nil) else { break }
                        line = truncated
                        width = CTLineGetTypographicBounds(line, nil, nil, nil)
                    }
                    let frame = NSRect(x: x, y: row.bounds.minY, width: width + 2 * inset, height: row.bounds.height)
                    result.append(Placement(frame: frame, baseline: row.baseline, line: line, inset: inset,
                                            verticalInset: font.pointSize / 7, active: active, label: hint.label))
                    x = frame.maxX + 2 * margin
                }
            }
            i = end
        }
        return result
    }

#if EDIT_AGENT_CHECKS
    var framesForCheck: [NSRect] { placements().map(\.frame) }
    var activeForCheck: [String] {
        placements().flatMap { item in item.active.map { (item.label as NSString).substring(with: $0) } }
    }
#endif

    func draw(in dirtyRect: NSRect, context: CGContext) {
        for item in placements() where item.frame.intersects(dirtyRect) {
            context.saveGState()
            context.clip(to: item.frame)
            if Self.showsBackground {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                CTLineGetTypographicBounds(item.line, &ascent, &descent, nil)
                let backing = NSRect(x: item.frame.minX, y: item.baseline - ascent,
                                     width: item.frame.width, height: ascent + descent)
                    .insetBy(dx: 0, dy: -item.verticalInset)
                NSColor.labelColor.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: backing, xRadius: 4, yRadius: 4).fill()
            }
            context.translateBy(x: item.frame.minX + item.inset, y: item.baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(item.line, context)
            context.restoreGState()
        }
    }
}
